// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console} from "forge-std/console.sol";
import {LedgerClaim} from "../src/LedgerClaim.sol";
import {LedgerScript} from "./LedgerScript.sol";

contract VerifyLedgerClaim is LedgerScript {
    function run() external view {
        Config memory config = _config();
        (address[] memory accounts, uint256[] memory amounts) = _readLedger();
        LedgerClaim claim = LedgerClaim(vm.envAddress("LEDGER_CLAIM"));

        require(claim.claimToken() == config.claimToken, "claimToken mismatch");
        require(claim.treasury() == config.treasury, "treasury mismatch");

        uint256 total;
        for (uint256 i; i < accounts.length; ++i) {
            require(
                claim.allocation(accounts[i]) == amounts[i],
                string.concat("allocation mismatch for ", vm.toString(accounts[i]))
            );
            total += amounts[i];
        }
        require(claim.accountCount() == accounts.length, "accountCount mismatch");
        require(claim.totalAllocated() == total, "totalAllocated mismatch");

        uint256 owed = claim.totalAllocated() - claim.totalClaimed();
        console.log("owner", claim.owner());
        console.log("finalized", claim.finalized());
        console.log("totalClaimed", claim.totalClaimed());
        console.log("claim token balance", config.claimToken.balanceOf(address(claim)));
        console.log("still owed", owed);
    }
}
