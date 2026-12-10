// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mintable} from "xmetro-mocks/ERC20Mintable.sol";
import {TestYTHOR} from "../contracts/TestYTHOR.sol";
import {TestTokenFaucet} from "../contracts/TestTokenFaucet.sol";

/// @notice Replaces the staging yTHOR with a vault that pays USDC the way uTHOR does, and the faucet,
/// whose yTHOR address is fixed; every other fixture stays. The new faucet takes the old one's amounts,
/// spread and cooldown, and gets the stock a fixtures deploy mints. The old faucet keeps its stock, so the
/// app still on it keeps working. ThorMigrationEscrow holds the yTHOR address too, so a system deploy follows.
contract RedeployYThor is Script {
    uint256 internal constant BASE_CHAIN_ID = 8453;

    function run() external {
        require(block.chainid == BASE_CHAIN_ID, "RedeployYThor: not Base");
        address owner = vm.envAddress("STAGING_OWNER");
        TestTokenFaucet old = TestTokenFaucet(vm.envAddress("OLD_FAUCET"));
        IERC20 thor = old.thor();
        IERC20 usdc = old.usdc();
        uint256[5] memory baseAmounts;
        for (uint256 i; i < baseAmounts.length; ++i) {
            baseAmounts[i] = old.baseAmounts(i);
        }

        vm.startBroadcast(owner);
        TestYTHOR yThor = new TestYTHOR(thor, usdc);
        TestTokenFaucet faucet = new TestTokenFaucet(
            owner, thor, yThor, old.uThor(), old.vThor(), usdc, baseAmounts, old.spreadBps(), old.cooldown()
        );
        ERC20Mintable(address(thor)).mint(address(faucet), 10_000_000e18);
        ERC20Mintable(address(usdc)).mint(address(faucet), 1_000_000e6);
        vm.stopBroadcast();

        string memory o = "ythor";
        vm.serializeAddress(o, "yTHOR", address(yThor));
        string memory json = vm.serializeAddress(o, "TestTokenFaucet", address(faucet));
        vm.createDir("output", true);
        vm.writeJson(json, "output/ythor.json");
        console2.log("New yTHOR and faucet written to staging/output/ythor.json");
    }
}
