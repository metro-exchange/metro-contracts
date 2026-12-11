// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";

import {MetroToken} from "../src/metro.sol";
import {xMETRO} from "../src/xMETRO.sol";

/// @notice Deploys METRO alone from a dedicated account, so the token can sit at a chosen address.
/// @dev The token is owned by TOKEN_OWNER from the first block; the deploying account keeps no role.
///      Deploy.s.sol then takes the address through EXISTING_METRO.
contract DeployMetroToken is Script {
    function run() external returns (address) {
        require(block.chainid == vm.envUint("EXPECTED_CHAIN_ID"), "DeployMetroToken: wrong chainId");
        address owner = vm.envAddress("TOKEN_OWNER");
        address deployer = vm.envAddress("METRO_DEPLOYER_ADDRESS");
        uint256 deployerPk = vm.envOr("METRO_DEPLOYER_PRIVATE_KEY", uint256(0));
        require(owner != address(0), "DeployMetroToken: zero owner");
        require(deployerPk == 0 || vm.addr(deployerPk) == deployer, "DeployMetroToken: signer/deployer mismatch");
        address expected = vm.envAddress("EXPECTED_METRO_ADDRESS");
        require(
            vm.computeCreateAddress(deployer, vm.getNonce(deployer)) == expected && expected.code.length == 0,
            "DeployMetroToken: unexpected address"
        );

        if (deployerPk != 0) vm.startBroadcast(deployerPk);
        else vm.startBroadcast(deployer);
        MetroToken metro = new MetroToken(vm.envString("METRO_NAME"), vm.envString("METRO_SYMBOL"), owner);
        vm.stopBroadcast();

        require(address(metro) == expected && metro.owner() == owner, "DeployMetroToken: readback");
        console2.log("METRO:", address(metro));
        return address(metro);
    }
}

/// @notice Deploys xMETRO alone from a dedicated account, bound to an already deployed METRO.
/// @dev Same inputs as Deploy.s.sol, which then takes the address through EXISTING_XMETRO.
contract DeployXMetroCore is Script {
    /// @dev THOR treasury Safe; the only address mainnet may exclude from migration rewards.
    address internal constant MAINNET_THOR_TREASURY = 0x7D8911eB1C72F0Ba29302bE30301B75Cec81F622;

    function run() external returns (address) {
        require(block.chainid == vm.envUint("EXPECTED_CHAIN_ID"), "DeployXMetroCore: wrong chainId");
        address owner = vm.envAddress("TOKEN_OWNER");
        address deployer = vm.envAddress("XMETRO_DEPLOYER_ADDRESS");
        uint256 deployerPk = vm.envOr("XMETRO_DEPLOYER_PRIVATE_KEY", uint256(0));
        address metro = vm.envAddress("EXISTING_METRO");
        address usdc = vm.envAddress("USDC");
        address excluded = vm.envAddress("MIGRATION_REWARD_EXCLUDED_ADDRESS");
        require(owner != address(0), "DeployXMetroCore: zero owner");
        require(deployerPk == 0 || vm.addr(deployerPk) == deployer, "DeployXMetroCore: signer/deployer mismatch");
        require(metro.code.length != 0 && usdc.code.length != 0, "DeployXMetroCore: token no code");
        require(
            block.chainid != 1 || excluded == MAINNET_THOR_TREASURY,
            "DeployXMetroCore: excluded address is not the THOR treasury"
        );
        address expected = vm.envAddress("EXPECTED_XMETRO_ADDRESS");
        require(
            vm.computeCreateAddress(deployer, vm.getNonce(deployer)) == expected && expected.code.length == 0,
            "DeployXMetroCore: unexpected address"
        );

        if (deployerPk != 0) vm.startBroadcast(deployerPk);
        else vm.startBroadcast(deployer);
        xMETRO core = new xMETRO(owner, metro, usdc, excluded, vm.envUint("YTHOR_REWARD_WEIGHT_BPS"));
        vm.stopBroadcast();

        require(
            address(core) == expected && core.owner() == owner && address(core.METRO()) == metro
                && core.migrationRewardExcludedAddress() == excluded,
            "DeployXMetroCore: readback"
        );
        console2.log("xMETRO:", address(core));
        return address(core);
    }
}
