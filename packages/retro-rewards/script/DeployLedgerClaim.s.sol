// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console} from "forge-std/console.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {LedgerClaim} from "../src/LedgerClaim.sol";
import {LedgerScript} from "./LedgerScript.sol";

contract DeployLedgerClaim is LedgerScript {
    uint256 constant BATCH_SIZE = 200;

    function run() external returns (LedgerClaim claim) {
        Config memory config = _config();
        (address[] memory accounts, uint256[] memory amounts) = _readLedger();

        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        claim = new LedgerClaim(config.claimToken, config.treasury, config.burnVault, deployer);
        for (uint256 start; start < accounts.length; start += BATCH_SIZE) {
            uint256 end = Math.min(start + BATCH_SIZE, accounts.length);
            (address[] memory batchAccounts, uint256[] memory batchAmounts) = _slice(accounts, amounts, start, end);
            claim.load(batchAccounts, batchAmounts);
        }
        vm.stopBroadcast();

        console.log("LedgerClaim", address(claim));
        console.log("rows", claim.accountCount());
        console.log("totalAllocated", claim.totalAllocated());
    }

    function _slice(address[] memory accounts, uint256[] memory amounts, uint256 start, uint256 end)
        private
        pure
        returns (address[] memory batchAccounts, uint256[] memory batchAmounts)
    {
        batchAccounts = new address[](end - start);
        batchAmounts = new uint256[](end - start);
        for (uint256 i = start; i < end; ++i) {
            batchAccounts[i - start] = accounts[i];
            batchAmounts[i - start] = amounts[i];
        }
    }
}
