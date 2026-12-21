// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {CommissionVault} from "../contracts/CommissionVault.sol";
import {ICommissionVault} from "../contracts/interfaces/ICommissionVault.sol";
import {MockUSDC} from "./CommissionVault.t.sol";
import {MockToken, FakeXMetro, MockSwapExecutor} from "./mocks/PayoutTokenMocks.sol";

contract CommissionVaultMigrationSimulationTest is Test {
    MockUSDC public usdc;
    CommissionVault public oldVault;

    address public operator = makeAddr("operator");
    address public guardian = makeAddr("guardian");
    address public distributor = makeAddr("distributor");
    address public treasury = makeAddr("treasury");
    address public affiliate1 = makeAddr("affiliate1");
    address public affiliate2 = makeAddr("affiliate2");

    uint256 constant MAX_CODE_DELTA = 1000e6;
    uint256 constant MAX_BATCH_DELTA = 10000e6;
    uint256 constant TIMELOCK = 24 hours;

    function setUp() public {
        usdc = new MockUSDC();
        oldVault = _deployVault(false);
    }

    function _deployVault(bool isMigrationTarget) internal returns (CommissionVault) {
        return new CommissionVault(
            address(usdc),
            distributor,
            operator,
            guardian,
            MAX_CODE_DELTA,
            MAX_BATCH_DELTA,
            isMigrationTarget,
            TIMELOCK,
            TIMELOCK
        );
    }

    function _settle(CommissionVault vault, string memory code, address addr, uint256 cumulative) internal {
        // Settlement no longer binds a payout; bind the code first, then settle the amount.
        if (vault.payoutAddress(keccak256(bytes(code))) == address(0)) {
            vault.ownerRegisterCode(code, addr);
        }
        string[] memory codes = new string[](1);
        codes[0] = code;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = cumulative;
        vm.prank(operator);
        vault.proposeSettlement(codes, amounts);
        vm.warp(block.timestamp + TIMELOCK);
        vault.activateSettlement();
    }

    function _codes1(string memory code) internal pure returns (string[] memory codes) {
        codes = new string[](1);
        codes[0] = code;
    }

    function test_migration_fullDrainThenSeedPreservesBindings() public {
        _settle(oldVault, "codeA", affiliate1, 60e6);
        _settle(oldVault, "codeB", affiliate2, 50e6);
        _settle(oldVault, "codeA", affiliate1, 100e6);

        usdc.mint(address(oldVault), 160e6);

        vm.prank(affiliate1);
        oldVault.claim("codeA");
        assertEq(oldVault.totalClaimed(), 100e6);
        assertLt(oldVault.totalClaimed(), oldVault.totalOwed());

        oldVault.ownerDistribute(_codes1("codeB"));
        assertEq(oldVault.totalClaimed(), oldVault.totalOwed());

        uint256 remaining = usdc.balanceOf(address(oldVault));
        assertEq(remaining, 10e6);
        oldVault.rescueToken(address(usdc), treasury, remaining);
        assertEq(usdc.balanceOf(address(oldVault)), 0);

        vm.prank(guardian);
        oldVault.pause();
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.Paused.selector);
        oldVault.registerCode("codeC");
        vm.prank(affiliate2);
        vm.expectRevert(ICommissionVault.Paused.selector);
        oldVault.claim("codeB");

        bytes32 hA = keccak256(bytes("codeA"));
        bytes32 hB = keccak256(bytes("codeB"));

        CommissionVault newVault = _deployVault(true);
        bytes32[] memory hashes = new bytes32[](2);
        hashes[0] = hA;
        hashes[1] = hB;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = oldVault.cumulativeAmount(hA);
        amounts[1] = oldVault.cumulativeAmount(hB);
        address[] memory payouts = new address[](2);
        payouts[0] = oldVault.payoutAddress(hA);
        payouts[1] = oldVault.payoutAddress(hB);
        newVault.seedClaimed(hashes, amounts, payouts);
        newVault.setPublicRegistrationEnabled(true);

        assertEq(newVault.payoutAddress(hA), affiliate1);
        assertEq(newVault.payoutAddress(hB), affiliate2);
        assertEq(newVault.cumulativeAmount(hA), 100e6);
        assertEq(newVault.claimed(hA), 100e6);
        assertEq(newVault.cumulativeAmount(hB), 50e6);
        assertEq(newVault.claimed(hB), 50e6);
        assertEq(newVault.requiredReserve(), 0);

        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.AlreadyRegistered.selector);
        newVault.registerCode("codeA");

        newVault.finalizeMigration();
        _settle(newVault, "codeA", affiliate1, 130e6);
        assertEq(newVault.getClaimable("codeA"), 30e6);
        assertEq(newVault.payoutAddress(hA), affiliate1);
        assertEq(newVault.getClaimable("codeB"), 0);
    }

    function test_migration_snapshotNotFrozenUntilCancelAndPause() public {
        string[] memory codes = new string[](1);
        codes[0] = "codeA";
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100e6;
        vm.prank(operator);
        oldVault.proposeSettlement(codes, amounts);

        assertTrue(oldVault.pendingActivationTime() != 0);

        vm.prank(guardian);
        oldVault.cancelSettlement();
        assertEq(oldVault.pendingActivationTime(), 0);

        vm.prank(guardian);
        oldVault.pause();
        assertTrue(oldVault.paused());
    }

    function test_migration_cannotRegisterOrSettleWhileSeeding() public {
        CommissionVault target = _deployVault(true);
        target.setPublicRegistrationEnabled(true);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.registerCode("codeA");

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100e6;
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.proposeSettlement(_codes1("codeA"), amounts);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.previewConversion(_codes1("codeA"), address(1));
    }

    function test_migration_seedCannotReplaceAnExistingBinding() public {
        CommissionVault target = _deployVault(true);
        target.ownerRegisterCode("codeA", affiliate1);
        bytes32[] memory hashes = new bytes32[](1);
        hashes[0] = keccak256("codeA");
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 50e6;
        address[] memory payouts = new address[](1);
        payouts[0] = affiliate2;
        vm.expectRevert(ICommissionVault.AlreadyKnown.selector);
        target.seedClaimed(hashes, amounts, payouts);
        assertEq(target.payoutAddress(hashes[0]), affiliate1);
    }

    function _import(CommissionVault target, bytes32 key) private {
        bytes32[] memory hashes = new bytes32[](1);
        hashes[0] = key;
        target.seedFromVault(oldVault, hashes);
    }

    function _pauseSource() private {
        vm.prank(guardian);
        oldVault.pause();
    }

    function test_migration_copiesRegistrationsButKeepsTargetClosed() public {
        oldVault.setPublicRegistrationEnabled(true);
        vm.prank(affiliate1);
        oldVault.registerCode("existing");
        _pauseSource();

        CommissionVault target = _deployVault(true);
        _import(target, keccak256("existing"));
        target.finalizeMigration();
        assertEq(target.payoutAddress(keccak256("existing")), affiliate1);
        assertFalse(target.publicRegistrationEnabled());
        vm.prank(affiliate2);
        vm.expectRevert(ICommissionVault.PublicRegistrationDisabled.selector);
        target.registerCode("new");
        target.ownerRegisterCode("new", affiliate2);
        assertEq(target.payoutAddress(keccak256("new")), affiliate2);
    }

    function test_migration_requiresFrozenSourceAndResolvedRecovery() public {
        oldVault.ownerRegisterCode("bound", affiliate1);
        CommissionVault target = _deployVault(true);
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, keccak256("bound"));
        vm.prank(operator);
        oldVault.proposeSettlement(_codes1("bound"), new uint256[](1));
        oldVault.ownerSetPayoutAddress("bound", affiliate2);
        _pauseSource();
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, keccak256("bound"));
        vm.prank(guardian);
        oldVault.cancelSettlement();
        vm.expectRevert(ICommissionVault.ChangePending.selector);
        _import(target, keccak256("bound"));
        vm.prank(guardian);
        oldVault.cancelPayoutChange("bound");
        _import(target, keccak256("bound"));
        assertEq(target.payoutAddress(keccak256("bound")), affiliate1);
    }

    function test_migration_rejectsUnpauseBetweenBatchesEvenWhenTotalsMatch() public {
        oldVault.ownerRegisterCode("bound", affiliate1);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        _import(target, keccak256("bound"));
        oldVault.unpause();
        vm.prank(affiliate1);
        oldVault.changePayoutAddress("bound", affiliate2);
        _pauseSource();
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        target.finalizeMigration();
    }

    function test_migration_sourceOverrideCannotChangeAcrossBatches() public {
        address first = address(new MockToken("FIRST"));
        address second = address(new MockToken("SECOND"));
        oldVault.setPayoutTokenAllowed(first, true);
        oldVault.setPayoutTokenAllowed(second, true);
        oldVault.ownerSetPayoutToken("deal", first);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        _import(target, keccak256("deal"));
        oldVault.ownerSetPayoutToken("deal", second);
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        target.finalizeMigration();
    }

    function test_migration_noManualTargetEditsDuringImport() public {
        oldVault.ownerRegisterCode("bound", affiliate1);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        _import(target, keccak256("bound"));
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.ownerRegisterCode("new", affiliate1);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.ownerSetPayoutAddress("bound", affiliate2);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.ownerSetPayoutToken("bound", address(0));
        target.finalizeMigration();
        target.ownerRegisterCode("new", affiliate1);
    }

    function test_migration_rejectsOverpaidEntryBeforeRestoringBalances() public {
        _settle(oldVault, "owed", affiliate1, 25e6);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        bytes32 key = keccak256("owed");
        vm.mockCall(address(oldVault), abi.encodeCall(ICommissionVault.claimed, (key)), abi.encode(25e6 + 1));
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, key);
        assertEq(target.totalOwed(), 0);
        assertEq(target.totalClaimed(), 0);
        assertEq(target.requiredReserve(), 0);
    }

    function test_migration_rejectsFirstPageWithExistingBindingOrOverride() public {
        oldVault.ownerRegisterCode("old", affiliate1);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        address token = address(new MockToken("TOKEN"));
        target.setPayoutTokenAllowed(token, true);
        target.ownerSetPayoutToken("future", token);
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, keccak256("old"));
        target.ownerSetPayoutToken("future", address(0));
        target.ownerRegisterCode("new", affiliate2);
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, keccak256("old"));
    }

    function test_migration_requiresAllBalancesBindingsAndOverrides() public {
        _settle(oldVault, "owed", affiliate1, 25e6);
        oldVault.ownerRegisterCode("zero", affiliate2);
        address token = address(new MockToken("TOKEN"));
        oldVault.setPayoutTokenAllowed(token, true);
        oldVault.ownerSetPayoutToken("deal", token);
        oldVault.ownerSetPayoutToken("deal", token);
        oldVault.ownerSetPayoutToken("cleared", token);
        oldVault.ownerSetPayoutToken("cleared", address(0));
        assertEq(oldVault.payoutTokenOverrideCount(), 1);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        usdc.mint(address(target), 25e6);
        _import(target, keccak256("owed"));
        vm.expectRevert(ICommissionVault.IncompleteMigration.selector);
        target.finalizeMigration();
        _import(target, keccak256("zero"));
        vm.expectRevert(ICommissionVault.IncompleteMigration.selector);
        target.finalizeMigration();
        _import(target, keccak256("deal"));
        vm.expectRevert(ICommissionVault.AlreadyKnown.selector);
        _import(target, keccak256("deal"));
        target.finalizeMigration();
        vm.expectRevert(ICommissionVault.MigrationAlreadyFinalized.selector);
        _import(target, keccak256("owed"));
    }

    function test_migration_singleSourceAndBoundedBatchesOnly() public {
        oldVault.ownerRegisterCode("bound", affiliate1);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        _import(target, keccak256("bound"));
        vm.expectRevert(ICommissionVault.EmptyBatch.selector);
        target.seedFromVault(oldVault, new bytes32[](0));
        vm.expectRevert(ICommissionVault.BatchTooLarge.selector);
        target.seedFromVault(oldVault, new bytes32[](201));
        vm.expectRevert(ICommissionVault.ZeroCodeHash.selector);
        _import(target, bytes32(0));
        vm.expectRevert(ICommissionVault.CodeNotOnChain.selector);
        _import(target, keccak256("missing"));
        bytes32[] memory hashes = new bytes32[](2);
        hashes[0] = hashes[1] = keccak256("bound");
        vm.expectRevert(ICommissionVault.AlreadyKnown.selector);
        target.seedFromVault(oldVault, hashes);
        assertEq(target.registeredCodeCount(), 0);
        CommissionVault other = _deployVault(false);
        other.ownerRegisterCode("bound", affiliate2);
        vm.prank(guardian);
        other.pause();
        bytes32[] memory firstPage = new bytes32[](1);
        firstPage[0] = keccak256("bound");
        target.seedFromVault(other, firstPage);
        assertEq(target.payoutAddress(firstPage[0]), affiliate2);
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        _import(target, keccak256("bound"));
        vm.expectRevert(ICommissionVault.InvalidMigrationSource.selector);
        target.seedClaimed(hashes, new uint256[](2), new address[](2));
    }

    function _configure(CommissionVault target, address executor, address staking, address other) private {
        target.setSwapExecutor(executor, staking);
        target.setPayoutTokenAllowed(staking, true);
        target.setPayoutTokenAllowed(other, true);
        target.setPayoutTokenMinAmount(staking, 10e6);
    }

    function test_migration_unpaidForcedBalanceAndRawPreferencesSurviveCutover() public {
        address executor = address(new MockSwapExecutor());
        FakeXMetro staking = new FakeXMetro(address(new MockToken("METRO")));
        address other = address(new MockToken("OTHER"));
        _configure(oldVault, executor, address(staking), other);
        _settle(oldVault, "paid", affiliate1, 100e6);
        usdc.mint(address(oldVault), 115e6);
        vm.prank(affiliate1);
        oldVault.claim("paid");
        _settle(oldVault, "paid", affiliate1, 105e6);
        _settle(oldVault, "opt-in", affiliate2, 8e6);
        vm.prank(affiliate1);
        oldVault.setPayoutToken("paid", other);
        oldVault.ownerSetPayoutToken("paid", address(staking));
        vm.prank(affiliate2);
        oldVault.setPayoutToken("opt-in", address(staking));
        oldVault.ownerRegisterCode("new", affiliate1);
        oldVault.ownerSetPayoutToken("unbound", address(staking));
        oldVault.setPayoutTokenAllowed(other, false);
        _pauseSource();

        CommissionVault target = _deployVault(true);
        _configure(target, executor, address(staking), other);
        target.setPayoutTokenAllowed(other, false);
        _import(target, keccak256("paid"));
        _import(target, keccak256("opt-in"));
        _import(target, keccak256("new"));
        _import(target, keccak256("unbound"));
        assertEq(target.totalOwed(), 113e6);
        assertEq(target.totalClaimed(), 100e6);
        assertEq(target.requiredReserve(), 13e6);
        assertEq(target.requiredTopUp(), 13e6);
        assertEq(target.getClaimable("paid"), 5e6);
        assertEq(target.payoutToken(keccak256("paid")), address(staking));
        assertEq(target.payoutTokenPreference(keccak256("paid")), other);
        assertEq(target.payoutTokenPreference(keccak256("opt-in")), address(staking));
        assertEq(target.payoutTokenOverride(keccak256("opt-in")), address(0));
        assertEq(target.payoutAddress(keccak256("new")), affiliate1);
        assertEq(target.payoutTokenOverride(keccak256("unbound")), address(staking));

        vm.expectRevert(ICommissionVault.VaultUnderfunded.selector);
        target.finalizeMigration();
        oldVault.rescueToken(address(usdc), address(target), usdc.balanceOf(address(oldVault)));
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.MigrationNotFinalized.selector);
        target.setPayoutToken("paid", address(0));
        target.finalizeMigration();
        vm.prank(operator);
        target.processIncoming();
        assertEq(usdc.balanceOf(distributor), 2e6);
        assertEq(usdc.balanceOf(address(target)), 13e6);

        _settle(target, "paid", affiliate1, 110e6);
        usdc.mint(address(target), 5e6);
        vm.prank(operator);
        target.convertEligible(
            _codes1("paid"), ICommissionVault.ConversionQuote(address(staking), 10e6, 10e18, block.timestamp + 1), ""
        );
        assertEq(staking.balanceOf(affiliate1), 10e18);
        assertEq(target.requiredReserve(), 8e6);
        assertEq(target.getClaimable("opt-in"), 8e6);
        target.ownerSetPayoutToken("paid", address(0));
        assertEq(target.payoutToken(keccak256("paid")), address(0));
        target.setPayoutTokenAllowed(other, true);
        assertEq(target.payoutToken(keccak256("paid")), other);
        vm.prank(affiliate2);
        target.setPayoutToken("opt-in", address(0));
        vm.prank(affiliate2);
        target.claim("opt-in");
        assertEq(target.requiredReserve(), 0);
        assertEq(usdc.balanceOf(affiliate2), 8e6);
    }

    function test_migration_legacyImportCanBeMigratedAgainWithUnpaidEarnings() public {
        CommissionVault first = _deployVault(true);
        bytes32[] memory hashes = new bytes32[](1);
        hashes[0] = keccak256("paid");
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100e6;
        address[] memory payouts = new address[](1);
        payouts[0] = affiliate1;
        first.seedClaimed(hashes, amounts, payouts);
        assertEq(first.registeredCodeCount(), 1);
        assertEq(first.totalOwed(), first.totalClaimed());
        first.ownerRegisterCode("unused", affiliate2);
        first.finalizeMigration();
        _settle(first, "paid", affiliate1, 108e6);
        usdc.mint(address(first), 8e6);
        vm.prank(guardian);
        first.pause();

        CommissionVault next = _deployVault(true);
        next.seedFromVault(first, hashes);
        first.rescueToken(address(usdc), address(next), 8e6);
        vm.expectRevert(ICommissionVault.IncompleteMigration.selector);
        next.finalizeMigration();
        hashes[0] = keccak256("unused");
        next.seedFromVault(first, hashes);
        next.finalizeMigration();
        assertEq(next.registeredCodeCount(), 2);
        assertEq(next.payoutAddress(hashes[0]), affiliate2);
        assertEq(next.getClaimable("paid"), 8e6);
        vm.prank(affiliate1);
        next.claim("paid");
        assertEq(usdc.balanceOf(affiliate1), 8e6);
        assertEq(next.totalClaimed(), 108e6);
        assertEq(next.requiredReserve(), 0);
    }

    function test_migration_unboundEntitlementKeepsReserveAndCannotBeRegisteredByAnyone() public {
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100e6;
        vm.prank(operator);
        oldVault.proposeSettlement(_codes1("owed"), amounts);
        vm.warp(block.timestamp + TIMELOCK);
        oldVault.activateSettlement();
        _pauseSource();
        CommissionVault target = _deployVault(true);
        _import(target, keccak256("owed"));
        vm.expectRevert(ICommissionVault.AlreadyKnown.selector);
        _import(target, keccak256("owed"));
        usdc.mint(address(target), 100e6);
        target.finalizeMigration();
        assertEq(target.requiredReserve(), 100e6);
        target.setPublicRegistrationEnabled(true);
        vm.prank(affiliate2);
        vm.expectRevert(ICommissionVault.CodeHasValue.selector);
        target.registerCode("owed");
        target.ownerRegisterCode("owed", affiliate1);
        vm.prank(affiliate1);
        target.claim("owed");
        assertEq(usdc.balanceOf(affiliate1), 100e6);
    }

    function testFuzz_migrationOnlyPaysTheOutstandingDelta(uint256 paid, uint256 owed, uint256 added) public {
        paid = bound(paid, 1, MAX_CODE_DELTA);
        owed = bound(owed, 0, MAX_CODE_DELTA);
        added = bound(added, 1, MAX_CODE_DELTA);
        _settle(oldVault, "active", affiliate1, paid);
        usdc.mint(address(oldVault), paid + owed);
        vm.prank(affiliate1);
        oldVault.claim("active");
        _settle(oldVault, "active", affiliate1, paid + owed);
        _pauseSource();
        CommissionVault target = _deployVault(true);
        _import(target, keccak256("active"));
        oldVault.rescueToken(address(usdc), address(target), owed);
        target.finalizeMigration();
        assertEq(target.requiredReserve(), owed);
        _settle(target, "active", affiliate1, paid + owed + added);
        assertEq(target.requiredTopUp(), added);
        usdc.mint(address(target), added);
        vm.prank(affiliate1);
        target.claim("active");
        assertEq(usdc.balanceOf(affiliate1), paid + owed + added);
        assertEq(target.totalClaimed(), target.totalOwed());
        assertEq(target.requiredReserve(), 0);
    }
}
