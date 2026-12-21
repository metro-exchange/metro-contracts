// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase} from "./VestingTestBase.sol";
import {BatchRehearsal} from "./BatchRehearsal.sol";

contract FundingBatchTest is VestingTestBase, BatchRehearsal {
    function test_StakeOnceForSevenGrants() public {
        metro.mint(safe, TOTAL);
        rehearse(factory, START);
    }
}
