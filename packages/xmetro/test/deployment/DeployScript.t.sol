// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MockAaveV4Giver} from "../mocks/MockAaveV4Giver.sol";

import {stdJson} from "forge-std/StdJson.sol";

import {Deploy} from "../../script/Deploy.s.sol";
import {UpgradeDeFiAdapter} from "../../script/UpgradeDeFiAdapter.s.sol";
import {ReplaceDeFiAdapter} from "../../script/ReplaceDeFiAdapter.s.sol";
import {VerifyDeployment} from "../../script/VerifyDeployment.s.sol";
import {DeployMetroToken, DeployXMetroCore} from "../../script/DeployTokens.s.sol";
import {IXMetroDeFiAdapterAdmin} from "../../script/DeFiAdapterScriptBase.sol";
import {ThorMigrationEscrow} from "../../src/ThorMigrationEscrow.sol";
import {MetroDistributorV1} from "../../src/MetroDistributorV1.sol";
import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";
import {MockRateLimitedForwarder} from "../mocks/MockRateLimitedForwarder.sol";
import {MetroToken} from "../../src/metro.sol";
import {xMETRO as XMetroCore} from "../../src/xMETRO.sol";
import {IXMetroDeFiAdapter} from "../../src/interfaces/IXMetroDeFiAdapter.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {MockSyrupUSDC} from "../mocks/MockSyrupUSDC.sol";
import {MockCommissionVault} from "../mocks/MockCommissionVault.sol";
import {
    MockAaveV3Pool,
    MockAaveV4Spoke,
    MockPoolPermissionManager,
    MockSyrupRouter
} from "../mocks/MockDepositProtocols.sol";

contract DeployScriptTest is Test {
    using stdJson for string;

    uint256 internal constant DEPLOYER_KEY = 0xD3F10;
    uint256 internal constant ADAPTER_RUNTIME = 20_755;
    uint256 internal constant CORE_RUNTIME = 23_439;
    bytes32 internal constant P_DEPOSIT = bytes32("P:deposit");
    bytes32 internal constant IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;
    bytes32 internal constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;
    bytes32 internal constant ADAPTER_FAMILY_ID = keccak256("XMETRO_DEFI_ADAPTER_FAMILY_V1");
    bytes32 internal constant ADAPTER_STORAGE_NAMESPACE =
        0x9bc90f8dcf23c06f51f48cd4ee75e247d4ecbe0523c3d7a0f6ecd330f0cd1f00;

    address internal finalOwner;
    ERC20Mintable internal usdc;
    ERC20Mintable internal usdt;
    ERC20Mintable internal wbtc;
    ERC20Mintable internal gho;
    ERC20Mintable internal xaut;
    MockSyrupUSDC internal syrupUsdc;
    ERC20Mintable internal thor;
    ERC20Mintable internal yThor;
    MockAaveV3Pool internal aaveV3;
    MockAaveV4Spoke internal aaveV4;
    MockAaveV4Giver internal giver;
    MockPoolPermissionManager internal permissions;
    MockSyrupRouter internal mapleRouter;
    Deploy internal deployScript;

    function setUp() public {
        finalOwner = makeAddr("final-multisig");
        usdc = new ERC20Mintable("USDC", "USDC", 6);
        usdt = new ERC20Mintable("USDT", "USDT", 6);
        wbtc = new ERC20Mintable("WBTC", "WBTC", 8);
        gho = new ERC20Mintable("GHO", "GHO", 18);
        xaut = new ERC20Mintable("XAUT", "XAUT", 6);
        syrupUsdc = new MockSyrupUSDC(address(usdc));
        thor = new ERC20Mintable("THOR", "THOR", 18);
        yThor = new ERC20Mintable("yTHOR", "yTHOR", 18);
        aaveV3 = new MockAaveV3Pool(address(usdc), 11e26);
        aaveV4 = new MockAaveV4Spoke(address(usdc), 7);
        giver = new MockAaveV4Giver(address(aaveV4));
        aaveV4.updatePositionManager(address(giver), true);
        permissions = new MockPoolPermissionManager();
        mapleRouter =
            new MockSyrupRouter(address(usdc), address(syrupUsdc), address(permissions), makeAddr("maple-admin"));
        syrupUsdc.configureMock(address(mapleRouter), address(permissions));
        permissions.setPermissionAdmin(makeAddr("maple-admin"), true);
        permissions.setPermissionAdmin(address(mapleRouter), true);
        permissions.setPoolBitmap(address(mapleRouter), P_DEPOSIT, 16);
        permissions.setLenderBitmap(address(mapleRouter), 16);
        _setRequiredEnvironment();
        deployScript = new Deploy();
    }

    // vm.setEnv changes process-wide state; keep deployment scenarios in one test so Forge's
    // parallel test execution cannot mix chain addresses, signer keys, or approved hashes.
    function test_DeploymentScriptAndPreflight() public {
        uint256 initialState = vm.snapshotState();
        _artifactHashMustBeApproved();
        _restore(initialState);
        _duplicateSwapOutputFailsBeforeAnyDeployment();
        _restore(initialState);
        _mainnetOnlyExcludesTheThorTreasury();
        _mismatchedDeployerFailsBeforeAnyDeployment();
        _restore(initialState);
        _noSwapRoutersDeploysWithSwapDisabled();
        _restore(initialState);
        _optionalSwapOutputsCanBeSkipped();
        _restore(initialState);
        _wrongChainIdFailsBeforeAnyDeployment();
        _restore(initialState);
        _targetOwnerIsDeployer();
        _restore(initialState);
        _tokensDeployedByOtherAccounts();
        _restore(initialState);
        _fullDryRunUsesReleaseArtifactsAndReadsEveryBinding();
    }

    function _tokensDeployedByOtherAccounts() private {
        address deployer = vm.addr(DEPLOYER_KEY);
        address metroDeployer = vm.addr(0xA11CE);
        address coreDeployer = vm.addr(0xB0B);
        address expectedMetro = vm.computeCreateAddress(metroDeployer, vm.getNonce(metroDeployer));
        address expectedCore = vm.computeCreateAddress(coreDeployer, vm.getNonce(coreDeployer));
        _set("OWNER", deployer);
        _set("TOKEN_OWNER", deployer);
        _set("METRO_DEPLOYER_ADDRESS", metroDeployer);
        _set("METRO_DEPLOYER_PRIVATE_KEY", uint256(0xA11CE));
        _set("XMETRO_DEPLOYER_ADDRESS", coreDeployer);
        _set("XMETRO_DEPLOYER_PRIVATE_KEY", uint256(0xB0B));

        _set("EXPECTED_METRO_ADDRESS", expectedCore);
        DeployMetroToken metroScript = new DeployMetroToken();
        vm.expectRevert("DeployMetroToken: unexpected address");
        metroScript.run();
        _set("EXPECTED_METRO_ADDRESS", expectedMetro);
        assertEq(metroScript.run(), expectedMetro);

        _set("EXISTING_METRO", expectedMetro);
        vm.expectRevert("Deploy: existing METRO and xMETRO go together");
        deployScript.run();
        _set("EXPECTED_XMETRO_ADDRESS", expectedCore);
        assertEq(new DeployXMetroCore().run(), expectedCore);
        _set("EXISTING_XMETRO", expectedCore);

        uint256 used = vm.snapshotState();
        vm.prank(deployer);
        MetroToken(expectedMetro).setMinter(deployer, true);
        vm.expectRevert("Deploy: existing METRO already used");
        deployScript.run();
        _restore(used);
        _set("OWNER", deployer);
        _set("EXISTING_METRO", expectedMetro);
        _set("EXISTING_XMETRO", expectedCore);
        _set("YTHOR_REWARD_WEIGHT_BPS", 17_501);
        vm.expectRevert("Deploy: existing xMETRO mismatch");
        deployScript.run();
        _set("YTHOR_REWARD_WEIGHT_BPS", 17_500);

        uint256 startingNonce = vm.getNonce(deployer);
        deployScript.run();
        string memory record = vm.readFile(_deploymentPath());
        assertTrue(record.readBool(".externalTokens"));
        assertEq(record.readAddress(".metro"), expectedMetro);
        assertEq(record.readAddress(".xMETRO"), expectedCore);
        assertEq(record.readAddress(".deFiAdapterImplementation"), vm.computeCreateAddress(deployer, startingNonce));
        assertEq(record.readAddress(".swapExecutor"), vm.computeCreateAddress(deployer, startingNonce + 4));
        assertEq(vm.getNonce(metroDeployer), 1);
        assertEq(vm.getNonce(coreDeployer), 1);
        assertEq(MetroToken(expectedMetro).owner(), deployer);
        assertTrue(MetroToken(expectedMetro).isMinter(expectedCore));
        assertEq(XMetroCore(expectedCore).migrationEscrow(), record.readAddress(".escrow"));
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        new VerifyDeployment().run();
        _setRequiredEnvironment();
    }

    function _targetOwnerIsDeployer() private {
        address deployer = vm.addr(DEPLOYER_KEY);
        _set("OWNER", deployer);
        deployScript.run();
        string memory record = vm.readFile(_deploymentPath());
        assertEq(record.readAddress(".owner"), deployer);
        assertEq(record.readAddress(".metroOwner"), deployer);
        assertEq(record.readAddress(".metroPendingOwner"), address(0));
        assertEq(record.readAddress(".coreOwner"), deployer);
        assertEq(record.readAddress(".corePendingOwner"), address(0));
        assertEq(record.readAddress(".escrowOwner"), deployer);
        assertEq(record.readAddress(".escrowPendingOwner"), address(0));
        assertEq(record.readAddress(".distributorOwner"), deployer);
        assertEq(record.readAddress(".distributorPendingOwner"), address(0));
        assertEq(record.readAddress(".swapExecutorOwner"), deployer);
        assertEq(record.readAddress(".swapExecutorPendingOwner"), address(0));
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        new VerifyDeployment().run();
    }

    function _acceptPendingOwnershipAndVerify() private {
        string memory record = vm.readFile(_deploymentPath());
        MetroToken metro = MetroToken(record.readAddress(".metro"));
        XMetroCore core = XMetroCore(record.readAddress(".xMETRO"));
        ThorMigrationEscrow escrow = ThorMigrationEscrow(record.readAddress(".escrow"));
        MetroDistributorV1 distributor = MetroDistributorV1(record.readAddress(".rewardDistributor"));
        address deployer = vm.addr(DEPLOYER_KEY);
        assertEq(record.readAddress(".owner"), finalOwner);
        assertEq(record.readAddress(".metroOwner"), deployer);
        assertEq(record.readAddress(".metroPendingOwner"), finalOwner);
        assertEq(metro.owner(), deployer);
        assertEq(metro.pendingOwner(), finalOwner);
        assertEq(record.readAddress(".coreOwner"), deployer);
        assertEq(record.readAddress(".escrowOwner"), deployer);
        assertEq(record.readAddress(".distributorOwner"), deployer);
        assertEq(record.readAddress(".corePendingOwner"), finalOwner);
        assertEq(record.readAddress(".escrowPendingOwner"), finalOwner);
        assertEq(record.readAddress(".distributorPendingOwner"), finalOwner);
        assertEq(core.owner(), deployer);
        assertEq(escrow.owner(), deployer);
        assertEq(distributor.owner(), deployer);
        address initialRecipient = record.readAddress(".forfeitureRecipient");
        address updatedRecipient = makeAddr("deployment-updated-recipient");
        assertEq(core.forfeitureRecipient(), initialRecipient);
        assertEq(initialRecipient, makeAddr("forfeiture"));
        assertEq(core.migrationRewardExcludedAddress(), makeAddr("excluded-treasury"));
        assertEq(record.readAddress(".migrationRewardExcludedAddress"), makeAddr("excluded-treasury"));
        vm.prank(finalOwner);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", finalOwner));
        core.setForfeitureRecipient(updatedRecipient);
        VerifyDeployment verifier = new VerifyDeployment();
        vm.expectRevert("VerifyDeploy: METRO");
        verifier.run();
        vm.prank(finalOwner);
        metro.acceptOwnership();
        vm.expectRevert("VerifyDeploy: Core ownership");
        verifier.run();
        vm.prank(finalOwner);
        core.acceptOwnership();
        vm.expectRevert("VerifyDeploy: Distributor owner");
        verifier.run();
        vm.prank(finalOwner);
        distributor.acceptOwnership();
        vm.expectRevert("VerifyDeploy: SwapExecutor owner");
        verifier.run();
        SwapExecutor executor = SwapExecutor(record.readAddress(".swapExecutor"));
        assertEq(record.readAddress(".swapExecutorOwner"), deployer);
        assertEq(record.readAddress(".swapExecutorPendingOwner"), finalOwner);
        vm.prank(finalOwner);
        executor.acceptOwnership();
        vm.expectRevert();
        verifier.run();
        vm.prank(finalOwner);
        escrow.acceptOwnership();
        verifier.run();
        assertEq(metro.owner(), finalOwner);
        assertEq(metro.pendingOwner(), address(0));
        assertEq(core.pendingOwner(), address(0));
        assertEq(escrow.pendingOwner(), address(0));
        assertEq(distributor.pendingOwner(), address(0));
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", deployer));
        core.setForfeitureRecipient(updatedRecipient);
        vm.prank(finalOwner);
        core.setForfeitureRecipient(updatedRecipient);
        assertEq(core.forfeitureRecipient(), updatedRecipient);
        assertEq(core.migrationRewardExcludedAddress(), makeAddr("excluded-treasury"));
        assertEq(vm.readFile(_deploymentPath()).readAddress(".forfeitureRecipient"), initialRecipient);
        assertEq(
            vm.readFile(_deploymentPath()).readAddress(".migrationRewardExcludedAddress"), makeAddr("excluded-treasury")
        );
        vm.expectRevert("VerifyDeploy: Core bindings");
        verifier.run();
        vm.prank(finalOwner);
        core.setForfeitureRecipient(initialRecipient);
        verifier.run();
        // All other owners are accepted; METRO alone must still block verification.
        vm.prank(finalOwner);
        metro.transferOwnership(deployer);
        assertEq(metro.owner(), finalOwner);
        vm.expectRevert("VerifyDeploy: METRO");
        verifier.run();
        vm.prank(deployer);
        metro.acceptOwnership();
        vm.prank(deployer);
        metro.transferOwnership(finalOwner);
        vm.expectRevert("VerifyDeploy: METRO");
        verifier.run();
        vm.prank(finalOwner);
        metro.acceptOwnership();
        verifier.run();
        assertEq(metro.pendingOwner(), address(0));
        assertEq(vm.readFile(_deploymentPath()).readAddress(".metroPendingOwner"), finalOwner);
        // Pending snapshots remain historical; final verification reads live contract state.
        assertEq(vm.readFile(_deploymentPath()).readAddress(".corePendingOwner"), finalOwner);
        vm.prank(finalOwner);
        core.transferOwnership(deployer);
        vm.expectRevert("VerifyDeploy: Core ownership");
        verifier.run();
        vm.prank(deployer);
        core.acceptOwnership();
        vm.expectRevert("VerifyDeploy: Core ownership");
        verifier.run();
        vm.prank(deployer);
        core.transferOwnership(finalOwner);
        vm.prank(finalOwner);
        core.acceptOwnership();
        verifier.run();
    }

    function _fullDryRunUsesReleaseArtifactsAndReadsEveryBinding() private {
        vm.setEnv("EXPECTED_CHAIN_ID", vm.toString(block.chainid));
        uint256 startingNonce = vm.getNonce(vm.addr(DEPLOYER_KEY));
        address predictedDistributor = vm.computeCreateAddress(vm.addr(DEPLOYER_KEY), startingNonce + 4);
        MockCommissionVault configuredVault = new MockCommissionVault(address(usdc), 100e6, predictedDistributor);
        _set("COMMISSION_VAULT", address(configuredVault));
        _set("MAX_COMMISSION_SPLIT_BPS", 1_000);
        _set(
            "REWARD_DISTRIBUTOR_FORWARDER",
            address(new MockRateLimitedForwarder(address(usdc), makeAddr("old-recipient")))
        );
        deployScript.run();
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        _acceptPendingOwnershipAndVerify();

        string memory json = vm.readFile(_deploymentPath());
        address deployer = vm.addr(DEPLOYER_KEY);
        MetroToken metro = MetroToken(json.readAddress(".metro"));
        XMetroCore core = XMetroCore(json.readAddress(".xMETRO"));
        address implementation = json.readAddress(".deFiAdapterImplementation");
        address proxy = json.readAddress(".deFiAdapterProxy");
        IXMetroDeFiAdapterAdmin adapter = IXMetroDeFiAdapterAdmin(proxy);
        MetroDistributorV1 distributor = MetroDistributorV1(json.readAddress(".rewardDistributor"));

        assertEq(json.readUint(".chainId"), block.chainid);
        assertEq(json.readUint(".deploymentNonce"), startingNonce);
        assertEq(json.readBytes32(".metroCodehash"), address(metro).codehash);
        assertEq(json.readBytes32(".xMetroCodehash"), address(core).codehash);
        assertEq(
            json.readBytes32(".adapterInitcodeHash"),
            _artifactInitcodeHash("out-adapter/XMetroDeFiAdapter.sol/XMetroDeFiAdapter.json")
        );
        assertEq(address(metro), vm.computeCreateAddress(deployer, startingNonce));
        assertEq(address(core), vm.computeCreateAddress(deployer, startingNonce + 1));
        assertEq(implementation, vm.computeCreateAddress(deployer, startingNonce + 2));
        assertEq(proxy, vm.computeCreateAddress(deployer, startingNonce + 3));
        assertEq(implementation.code.length, ADAPTER_RUNTIME);
        assertEq(address(core).code.length, CORE_RUNTIME);
        assertEq(json.readBytes32(".deFiAdapterImplementationCodehash"), implementation.codehash);
        assertEq(json.readAddress(".proxyImplementationReadback"), implementation);
        assertEq(json.readBytes32(".proxyImplementationSlot"), IMPLEMENTATION_SLOT);
        assertEq(json.readBytes32(".proxyAdminSlotValue"), bytes32(0));
        assertEq(json.readBytes32(".proxyBeaconSlotValue"), bytes32(0));
        assertEq(json.readBytes32(".adapterFamilyId"), ADAPTER_FAMILY_ID);
        assertEq(json.readBytes32(".adapterStorageNamespace"), ADAPTER_STORAGE_NAMESPACE);
        assertEq(json.readUint(".adapterEpoch"), 1);
        assertEq(vm.load(proxy, IMPLEMENTATION_SLOT), bytes32(uint256(uint160(implementation))));
        assertEq(vm.load(proxy, ADMIN_SLOT), bytes32(0));
        assertEq(vm.load(proxy, BEACON_SLOT), bytes32(0));

        assertEq(core.owner(), finalOwner);
        assertEq(core.migrationRewardExcludedAddress(), vm.envAddress("MIGRATION_REWARD_EXCLUDED_ADDRESS"));
        assertEq(json.readAddress(".migrationRewardExcludedAddress"), core.migrationRewardExcludedAddress());
        assertFalse(core.paused());
        assertEq(core.deFiAdapter(), proxy);
        assertEq(core.deFiAdapterEpoch(), 1);
        assertEq(core.rewardDistributor(), address(distributor));
        assertEq(metro.owner(), finalOwner);
        assertTrue(metro.isMinter(address(core)));
        assertFalse(metro.isMinter(deployer));
        assertFalse(metro.isMinter(finalOwner));
        assertEq(distributor.owner(), finalOwner);
        assertEq(json.readBytes32(".rewardDistributorCodehash"), address(distributor).codehash);
        assertEq(json.readBytes32(".escrowCodehash"), json.readAddress(".escrow").codehash);
        assertEq(distributor.commissionVault(), address(configuredVault));
        assertEq(distributor.maxCommissionSplitBps(), 1_000);
        SwapExecutor executor = SwapExecutor(json.readAddress(".swapExecutor"));
        assertEq(address(executor), vm.computeCreateAddress(deployer, startingNonce + 6));
        assertEq(json.readBytes32(".swapExecutorCodehash"), address(executor).codehash);
        assertEq(executor.owner(), finalOwner);
        assertTrue(executor.callers(address(distributor)));
        assertEq(executor.routerV2(), vm.envAddress("ROUTER_V2"));
        assertEq(executor.oneInchRouter(), vm.envAddress("ONEINCH_ROUTER"));
        assertEq(address(distributor.swapExecutor()), address(executor));
        assertEq(distributor.treasury(), makeAddr("distributor-treasury"));
        assertEq(distributor.polVault(), makeAddr("pol-vault"));
        assertEq(address(distributor.forwarder()), vm.envAddress("REWARD_DISTRIBUTOR_FORWARDER"));
        assertEq(json.readAddress(".distributorForwarder"), address(distributor.forwarder()));
        assertEq(distributor.STAKERS_BPS(), 5_000);
        assertEq(json.readAddress(".commissionVault"), address(configuredVault));
        assertEq(json.readAddress(".commissionVaultUsdc"), address(usdc));
        assertEq(json.readAddress(".commissionVaultDistributor"), address(distributor));
        assertEq(json.readBytes32(".commissionVaultCodehash"), address(configuredVault).codehash);
        assertTrue(json.readBool(".commissionVaultMigrationFinalized"));
        assertFalse(json.readBool(".commissionVaultPaused"));
        assertEq(metro.cap(), 100_000_000 ether);
        assertEq(json.readUint(".metroMaxSupply"), 100_000_000 ether);
        assertEq(json.readUint(".yThorRewardWeightBps"), 17_500);

        assertEq(adapter.xMETRO(), address(core));
        assertEq(adapter.USDC(), address(usdc));
        assertEq(adapter.METRO(), address(metro));
        assertEq(adapter.logicEpoch(), 1);
        assertEq(adapter.implementationVersion(), 2);
        assertEq(json.readAddress(".routerV2"), address(usdt));
        assertEq(json.readAddress(".routerV3"), address(wbtc));
        assertEq(json.readAddress(".oneInchRouter"), address(gho));

        _assertStrategy(adapter, json.readBytes32(".swapMetroStrategyId"), IXMetroDeFiAdapter.StrategyKind.SwapMetro);
        _assertStrategy(adapter, json.readBytes32(".swapUsdtStrategyId"), IXMetroDeFiAdapter.StrategyKind.AutoSwap);
        _assertStrategy(adapter, json.readBytes32(".swapWbtcStrategyId"), IXMetroDeFiAdapter.StrategyKind.AutoSwap);
        _assertStrategy(adapter, json.readBytes32(".swapGhoStrategyId"), IXMetroDeFiAdapter.StrategyKind.AutoSwap);
        _assertStrategy(adapter, json.readBytes32(".swapXautStrategyId"), IXMetroDeFiAdapter.StrategyKind.AutoSwap);
        _assertStrategy(adapter, json.readBytes32(".swapSyrupUsdcStrategyId"), IXMetroDeFiAdapter.StrategyKind.AutoSwap);
        _assertStrategy(adapter, json.readBytes32(".aaveV3StrategyId"), IXMetroDeFiAdapter.StrategyKind.AaveV3);
        _assertStrategy(adapter, json.readBytes32(".aaveV4StrategyId"), IXMetroDeFiAdapter.StrategyKind.AaveV4);
        _assertStrategy(adapter, json.readBytes32(".mapleStrategyId"), IXMetroDeFiAdapter.StrategyKind.Maple);

        assertEq(json.readAddress(".aaveV3Pool"), address(aaveV3));
        assertEq(json.readAddress(".aaveV3AUsdc"), address(aaveV3.aUsdc()));
        assertEq(json.readUint(".aaveV3ReferralCode"), 42);
        assertEq(json.readAddress(".aaveV4Spoke"), address(aaveV4));
        assertEq(json.readAddress(".aaveV4Giver"), address(giver));
        assertEq(json.readUint(".aaveV4UsdcReserveId"), 7);
        assertEq(json.readAddress(".mapleSyrupRouter"), address(mapleRouter));
        assertEq(json.readAddress(".mapleSyrupUsdc"), address(syrupUsdc));
        assertEq(json.readBytes32(".mapleDepositData"), bytes32(0));

        assertEq(IXMetroDeFiAdapter(implementation).xMETRO(), address(0));
        assertEq(usdc.balanceOf(implementation), 0);
        assertEq(usdc.allowance(address(core), proxy), 0);
        assertEq(usdc.allowance(proxy, address(aaveV3)), 0);
        assertEq(usdc.allowance(proxy, address(aaveV4)), 0);
        assertEq(usdc.allowance(proxy, address(giver)), 0);
        assertEq(usdc.allowance(proxy, address(mapleRouter)), 0);

        _set("XMETRO", address(core));
        assertEq(core.owner(), finalOwner);
        assertEq(core.migrationRewardExcludedAddress(), vm.envAddress("MIGRATION_REWARD_EXCLUDED_ADDRESS"));
        assertEq(json.readAddress(".migrationRewardExcludedAddress"), core.migrationRewardExcludedAddress());
        assertFalse(core.paused());

        address implementationDeployer = makeAddr("implementation-deployer");
        _set("XMETRO", address(core));
        _set("DEFI_ADAPTER_PROXY", proxy);
        _set("UPGRADE_CALLER", finalOwner);
        _set("IMPLEMENTATION_DEPLOYER", implementationDeployer);
        _set("UPGRADE_CALLER_PRIVATE_KEY", 0);
        _set("IMPLEMENTATION_DEPLOYER_PRIVATE_KEY", 0);
        vm.setEnv("NEW_ADAPTER_ARTIFACT", "out-adapter/XMetroDeFiAdapterV2.sol/XMetroDeFiAdapterV2.json");
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        vm.setEnv("ADAPTER_MIGRATION_DATA", "0x");
        UpgradeDeFiAdapter upgradeScript = new UpgradeDeFiAdapter();
        vm.setEnv("EXPECTED_NEW_IMPLEMENTATION_INITCODE_HASH", vm.toString(bytes32(uint256(1))));
        vm.expectRevert("Upgrade: artifact initcode hash");
        upgradeScript.run();
        vm.setEnv(
            "EXPECTED_NEW_IMPLEMENTATION_INITCODE_HASH",
            vm.toString(_artifactInitcodeHash("out-adapter/XMetroDeFiAdapterV2.sol/XMetroDeFiAdapterV2.json"))
        );

        address predictedV2 = vm.computeCreateAddress(implementationDeployer, 0);
        upgradeScript.run();
        string memory upgradeJson =
            vm.readFile(string.concat("deployments/", vm.toString(block.chainid), "/adapter-upgrade.json"));
        assertEq(upgradeJson.readAddress(".proxy"), proxy);
        assertEq(upgradeJson.readAddress(".oldImplementation"), implementation);
        assertEq(upgradeJson.readAddress(".newImplementation"), predictedV2);
        assertEq(predictedV2.code.length, ADAPTER_RUNTIME);
        assertEq(adapter.logicEpoch(), 2);
        assertEq(adapter.implementationVersion(), 3);
        assertEq(upgradeJson.readUint(".oldLogicEpoch"), 1);
        assertEq(upgradeJson.readUint(".newLogicEpoch"), 2);
        assertEq(upgradeJson.readUint(".oldImplementationVersion"), 2);
        assertEq(upgradeJson.readUint(".newImplementationVersion"), 3);
        assertEq(core.deFiAdapter(), proxy);
        assertFalse(core.paused());
        {
            string memory activeAddresses = vm.readFile(_deploymentPath());
            assertEq(activeAddresses.readAddress(".deFiAdapterImplementation"), predictedV2);
            assertEq(activeAddresses.readBytes32(".deFiAdapterImplementationCodehash"), predictedV2.codehash);
            assertEq(activeAddresses.readAddress(".proxyImplementationReadback"), predictedV2);
            assertEq(activeAddresses.readUint(".adapterEpoch"), 1);
            assertEq(activeAddresses.readUint(".adapterLogicEpoch"), 2);
            assertEq(activeAddresses.readUint(".adapterImplementationVersion"), 3);
        }

        bytes32 disabledAaveV3Id = vm.readFile(_deploymentPath()).readBytes32(".aaveV3StrategyId");
        aaveV3.setGetterRevert(true);
        vm.prank(finalOwner);
        adapter.setAaveV3Config(address(0), address(0), 0, false, false);
        assertFalse(adapter.strategyInfo(disabledAaveV3Id).enabled);

        address replacementDeployer = makeAddr("replacement-deployer");
        _set("DEFI_ADAPTER_PROXY", proxy);
        _set("REPLACEMENT_CALLER", finalOwner);
        _set("REPLACEMENT_DEPLOYER", replacementDeployer);
        _set("REPLACEMENT_CALLER_PRIVATE_KEY", 0);
        _set("REPLACEMENT_DEPLOYER_PRIVATE_KEY", 0);
        vm.setEnv("REPLACEMENT_ADAPTER_ARTIFACT", "out-adapter/XMetroDeFiAdapterV2.sol/XMetroDeFiAdapterV2.json");
        vm.setEnv(
            "EXPECTED_REPLACEMENT_IMPLEMENTATION_INITCODE_HASH",
            vm.toString(_artifactInitcodeHash("out-adapter/XMetroDeFiAdapterV2.sol/XMetroDeFiAdapterV2.json"))
        );
        vm.setEnv(
            "SWAP_OUTPUT_TOKENS",
            string.concat(
                vm.toString(address(usdt)),
                ",",
                vm.toString(address(wbtc)),
                ",",
                vm.toString(address(gho)),
                ",",
                vm.toString(address(xaut)),
                ",",
                vm.toString(address(syrupUsdc))
            )
        );
        address predictedReplacementImplementation = vm.computeCreateAddress(replacementDeployer, 0);
        address predictedReplacementProxy = vm.computeCreateAddress(replacementDeployer, 1);
        ReplaceDeFiAdapter replacementScript = new ReplaceDeFiAdapter();
        vm.expectRevert("Replace: core must be paused");
        replacementScript.run();
        vm.prank(finalOwner);
        core.pause();
        vm.setEnv("EXPECTED_REPLACEMENT_IMPLEMENTATION_INITCODE_HASH", vm.toString(bytes32(uint256(1))));
        vm.expectRevert("Replace: artifact initcode hash");
        replacementScript.run();
        vm.setEnv(
            "EXPECTED_REPLACEMENT_IMPLEMENTATION_INITCODE_HASH",
            vm.toString(_artifactInitcodeHash("out-adapter/XMetroDeFiAdapterV2.sol/XMetroDeFiAdapterV2.json"))
        );
        replacementScript.run();

        string memory replacementJson =
            vm.readFile(string.concat("deployments/", vm.toString(block.chainid), "/adapter-replacement.json"));
        assertEq(replacementJson.readAddress(".oldProxy"), proxy);
        assertEq(replacementJson.readAddress(".newProxy"), predictedReplacementProxy);
        assertEq(replacementJson.readAddress(".newImplementation"), predictedReplacementImplementation);
        assertEq(replacementJson.readUint(".oldAdapterEpoch"), 1);
        assertEq(replacementJson.readUint(".newAdapterEpoch"), 2);
        assertFalse(replacementJson.readBool(".requiresAaveV4Reauthorization"));
        assertTrue(replacementJson.readBool(".requiresMapleReauthorization"));
        assertEq(core.deFiAdapter(), predictedReplacementProxy);
        assertEq(core.deFiAdapterEpoch(), 2);
        assertTrue(core.paused());
        IXMetroDeFiAdapterAdmin replacementAdapter = IXMetroDeFiAdapterAdmin(predictedReplacementProxy);
        assertEq(replacementAdapter.logicEpoch(), 1);
        assertEq(replacementAdapter.implementationVersion(), 3);
        assertEq(replacementAdapter.xMETRO(), address(core));
        _assertAaveV3Cleared(replacementAdapter);
        assertFalse(replacementAdapter.strategyInfo(disabledAaveV3Id).enabled);
        assertEq(usdc.allowance(address(core), proxy), 0);
        assertEq(usdc.allowance(address(core), predictedReplacementProxy), 0);
        {
            string memory activeAddresses = vm.readFile(_deploymentPath());
            assertEq(activeAddresses.readAddress(".deFiAdapterProxy"), predictedReplacementProxy);
            assertEq(activeAddresses.readAddress(".deFiAdapterImplementation"), predictedReplacementImplementation);
            assertEq(activeAddresses.readAddress(".proxyImplementationReadback"), predictedReplacementImplementation);
            assertEq(activeAddresses.readUint(".adapterEpoch"), 2);
            assertEq(activeAddresses.readUint(".adapterLogicEpoch"), 1);
            assertEq(activeAddresses.readUint(".adapterImplementationVersion"), 3);
            assertFalse(activeAddresses.readBool(".aaveV3Enabled"));
            assertEq(activeAddresses.readAddress(".aaveV3Pool"), address(0));
            assertEq(activeAddresses.readAddress(".aaveV3AUsdc"), address(0));
            assertEq(activeAddresses.readBytes32(".aaveV3StrategyId"), bytes32(0));
        }
        _setRequiredEnvironment();
    }

    function _wrongChainIdFailsBeforeAnyDeployment() private {
        address deployer = vm.addr(DEPLOYER_KEY);
        uint256 nonceBefore = vm.getNonce(deployer);
        vm.chainId(block.chainid + 1);
        vm.expectRevert("Deploy: wrong chainId");
        deployScript.run();
        assertEq(vm.getNonce(deployer), nonceBefore);
    }

    function _mainnetOnlyExcludesTheThorTreasury() private {
        uint256 chainId = block.chainid;
        vm.chainId(1);
        _set("EXPECTED_CHAIN_ID", uint256(1));
        vm.expectRevert("Deploy: excluded address is not the THOR treasury");
        deployScript.run();
        vm.chainId(chainId);
        _setRequiredEnvironment();
    }

    function _mismatchedDeployerFailsBeforeAnyDeployment() private {
        _set("DEPLOYER_ADDRESS", makeAddr("wrong-deployer"));
        vm.expectRevert("Deploy: signer/deployer mismatch");
        deployScript.run();
        _setRequiredEnvironment();
    }

    function _artifactHashMustBeApproved() private {
        vm.setEnv("EXPECTED_ADAPTER_INITCODE_HASH", vm.toString(bytes32(uint256(1))));
        vm.expectRevert("Deploy: Adapter artifact mismatch");
        deployScript.run();
        _setRequiredEnvironment();
    }

    function _optionalSwapOutputsCanBeSkipped() private {
        _set("REWARD_TOKEN_OUT_GHO", address(0));
        _set("REWARD_TOKEN_OUT_XAUT", address(0));
        deployScript.run();
        string memory record = vm.readFile(_deploymentPath());
        assertEq(record.readAddress(".tokenOutGho"), address(0));
        assertEq(record.readBytes32(".swapGhoStrategyId"), bytes32(0));
        assertEq(record.readAddress(".tokenOutXaut"), address(0));
        assertEq(record.readBytes32(".swapXautStrategyId"), bytes32(0));
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        _acceptPendingOwnershipAndVerify();
        _setRequiredEnvironment();
    }

    function _noSwapRoutersDeploysWithSwapDisabled() private {
        _set("ROUTER_V2", address(0));
        _set("ROUTER_V3", address(0));
        _set("ONEINCH_ROUTER", address(0));
        _set("REWARD_TOKEN_OUT_USDT", address(0));
        _set("REWARD_TOKEN_OUT_WBTC", address(0));
        _set("REWARD_TOKEN_OUT_GHO", address(0));
        _set("REWARD_TOKEN_OUT_XAUT", address(0));
        _set("REWARD_TOKEN_OUT_SYRUP_USDC", address(0));
        deployScript.run();
        string memory record = vm.readFile(_deploymentPath());
        assertEq(record.readAddress(".routerV2"), address(0));
        assertEq(record.readBytes32(".swapUsdtStrategyId"), bytes32(0));
        vm.setEnv("DEPLOYMENT_JSON", _deploymentPath());
        _acceptPendingOwnershipAndVerify();
        _setRequiredEnvironment();
    }

    function _duplicateSwapOutputFailsBeforeAnyDeployment() private {
        _set("REWARD_TOKEN_OUT_WBTC", address(usdt));
        vm.expectRevert("Deploy: duplicate output token");
        deployScript.run();
        _setRequiredEnvironment();
    }

    function _assertStrategy(IXMetroDeFiAdapterAdmin adapter, bytes32 id, IXMetroDeFiAdapter.StrategyKind expectedKind)
        private
        view
    {
        IXMetroDeFiAdapter.StrategyInfo memory info = adapter.strategyInfo(id);
        assertEq(uint8(info.kind), uint8(expectedKind));
        assertTrue(info.enabled);
        assertTrue(info.autoEnabled);
        assertEq(info.logicEpoch, 1);
        assertGt(info.domainRevision, 0);
        assertGt(info.strategyRevision, 0);
    }

    function _assertAaveV3Cleared(IXMetroDeFiAdapterAdmin adapter) private view {
        IXMetroDeFiAdapterAdmin.AaveV3Config memory config;
        (,,,,,,,, config,,) = adapter.configuration();
        assertEq(config.pool, address(0));
        assertEq(config.aToken, address(0));
        assertEq(config.referralCode, 0);
    }

    function _setRequiredEnvironment() private {
        _set("EXISTING_METRO", address(0));
        _set("EXISTING_XMETRO", address(0));
        _set("EXPECTED_CHAIN_ID", block.chainid);
        _set("DEPLOYER_PRIVATE_KEY", DEPLOYER_KEY);
        _set("DEPLOYER_ADDRESS", vm.addr(DEPLOYER_KEY));
        _set("OWNER", finalOwner);
        _set("USDC", address(usdc));
        vm.setEnv("METRO_NAME", "METRO");
        vm.setEnv("METRO_SYMBOL", "METRO");
        _set("FORFEITURE_RECIPIENT", makeAddr("forfeiture"));
        _set("MIGRATION_REWARD_EXCLUDED_ADDRESS", makeAddr("excluded-treasury"));
        vm.setEnv("ADAPTER_ARTIFACT", "out-adapter/XMetroDeFiAdapter.sol/XMetroDeFiAdapter.json");
        vm.setEnv(
            "EXPECTED_ADAPTER_INITCODE_HASH",
            vm.toString(_artifactInitcodeHash("out-adapter/XMetroDeFiAdapter.sol/XMetroDeFiAdapter.json"))
        );

        _set("ROUTER_V2", address(usdt));
        _set("ROUTER_V3", address(wbtc));
        _set("ONEINCH_ROUTER", address(gho));
        _set("REWARD_TOKEN_OUT_USDT", address(usdt));
        _set("REWARD_TOKEN_OUT_WBTC", address(wbtc));
        _set("REWARD_TOKEN_OUT_GHO", address(gho));
        _set("REWARD_TOKEN_OUT_XAUT", address(xaut));
        _set("REWARD_TOKEN_OUT_SYRUP_USDC", address(syrupUsdc));

        vm.setEnv("AAVE_V3_ENABLED", "true");
        _set("AAVE_V3_POOL", address(aaveV3));
        _set("AAVE_V3_AUSDC", address(aaveV3.aUsdc()));
        _set("AAVE_V3_REFERRAL_CODE", 42);
        vm.setEnv("AAVE_V4_ENABLED", "true");
        _set("AAVE_V4_SPOKE", address(aaveV4));
        _set("AAVE_V4_GIVER", address(giver));
        _set("AAVE_V4_USDC_RESERVE_ID", 7);
        vm.setEnv("MAPLE_ENABLED", "true");
        _set("MAPLE_SYRUP_ROUTER", address(mapleRouter));
        _set("MAPLE_SYRUP_USDC", address(syrupUsdc));
        vm.setEnv("MAPLE_DEPOSIT_DATA", vm.toString(bytes32(0)));

        _set("REWARD_DISTRIBUTOR_OPERATOR", address(0));
        _set("REWARD_DISTRIBUTOR_TREASURY", makeAddr("distributor-treasury"));
        _set("REWARD_DISTRIBUTOR_POL_VAULT", makeAddr("pol-vault"));
        _set("REWARD_DISTRIBUTOR_FORWARDER", address(0));
        _set("AUTO_COMPOUND_OPERATOR", makeAddr("keeper"));
        _set("COMMISSION_VAULT", address(0));
        _set("MAX_COMMISSION_SPLIT_BPS", 0);
        vm.setEnv("CONTRIBUTORS", "");

        _set("THOR", address(thor));
        _set("YTHOR", address(yThor));
        uint256 start = block.timestamp + 1 days;
        _set("MIGRATION_START_TIME", start);
        _set("CAP_THOR", 40_000_000 ether);
        _set("CAP_YTHOR", 40_000_000 ether);
        _set("RATIO_THOR", 1 ether);
        _set("RATIO_YTHOR", 1 ether);
        _set("YTHOR_REWARD_WEIGHT_BPS", 17_500);
        _set("DEADLINE_THOR", start + 30 days);
        _set("DEADLINE_YTHOR", start + 30 days);
    }

    function _set(string memory key, address value) private {
        vm.setEnv(key, vm.toString(value));
    }

    function _set(string memory key, uint256 value) private {
        vm.setEnv(key, vm.toString(value));
    }

    function _restore(uint256 initialState) private {
        assertTrue(vm.revertToState(initialState));
        _setRequiredEnvironment();
    }

    function _deploymentPath() private view returns (string memory) {
        return string.concat("deployments/", vm.toString(block.chainid), "/addresses.json");
    }

    function _artifactInitcodeHash(string memory path) private view returns (bytes32) {
        return keccak256(vm.parseJsonBytes(vm.readFile(path), ".bytecode.object"));
    }
}
