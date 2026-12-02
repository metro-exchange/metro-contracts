// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TestUTHOR} from "../contracts/TestUTHOR.sol";
import {TestTokenFaucet} from "../contracts/TestTokenFaucet.sol";

/// @notice Replaces the staging uTHOR vault and the faucet, whose uTHOR address is fixed, and keeps every
/// other fixture. The new faucet takes the old one's amounts, spread, cooldown and token stock.
contract RedeployUThor is Script {
    uint256 internal constant BASE_CHAIN_ID = 8453;

    function run() external {
        require(block.chainid == BASE_CHAIN_ID, "RedeployUThor: not Base");
        address owner = vm.envAddress("STAGING_OWNER");
        TestTokenFaucet old = TestTokenFaucet(vm.envAddress("OLD_FAUCET"));
        IERC20 thor = old.thor();
        IERC20 yThor = old.yThor();
        IERC20 usdc = old.usdc();
        uint256[5] memory baseAmounts;
        for (uint256 i; i < baseAmounts.length; ++i) {
            baseAmounts[i] = old.baseAmounts(i);
        }

        vm.startBroadcast(owner);
        TestUTHOR uThor = new TestUTHOR(thor, usdc);
        TestTokenFaucet faucet = new TestTokenFaucet(
            owner, thor, yThor, uThor, old.vThor(), usdc, baseAmounts, old.spreadBps(), old.cooldown()
        );
        IERC20[3] memory stock = [thor, yThor, usdc];
        for (uint256 i; i < stock.length; ++i) {
            old.withdraw(stock[i], address(faucet), stock[i].balanceOf(address(old)));
        }
        vm.stopBroadcast();

        string memory o = "uthor";
        vm.serializeAddress(o, "uTHOR", address(uThor));
        string memory json = vm.serializeAddress(o, "TestTokenFaucet", address(faucet));
        vm.createDir("output", true);
        vm.writeJson(json, "output/uthor.json");
        console2.log("New uTHOR and faucet written to staging/output/uthor.json");
    }
}
