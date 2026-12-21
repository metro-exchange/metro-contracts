// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant} from "./VestingTestBase.sol";

contract AccountingTest is VestingTestBase {
    /// @dev An independent model counts down the remaining locked fraction, rounding up.
    function remaining(uint256 amount, uint256 timestamp) internal pure returns (uint256) {
        if (timestamp < CLIFF) return amount;
        if (timestamp >= END) return 0;
        uint256 duration = END - CLIFF;
        return ((amount - amount / 6) * (END - timestamp) + duration - 1) / duration;
    }

    function testFuzz_AllSharesAccountedForAfterPayoutsAndOptionalRevocation(
        uint128 amount,
        uint128 extra,
        uint64 first,
        uint64 second,
        bool revoke
    ) public {
        amount = uint128(bound(amount, 1, 90_000_000 ether));
        extra = uint128(bound(extra, 0, 1_000_000 ether));
        first = uint64(bound(first, START, END));
        second = uint64(bound(second, first, END));
        stake(amount + extra);
        Grant a = create(A, alice, amount, START);
        if (extra != 0) {
            vm.prank(safe);
            assertTrue(core.transfer(address(a), extra));
        }

        vm.warp(first);
        uint256 firstLock = remaining(amount, first);
        vm.startPrank(alice);
        assertEq(a.release(), amount + extra - firstLock);
        assertEq(a.release(), 0);
        vm.stopPrank();
        assertEq(core.balanceOf(address(a)), firstLock);

        vm.warp(second);
        uint256 secondLock = remaining(amount, second);
        assertEq(a.releasable(), firstLock - secondLock);
        uint256 returned;
        if (revoke && secondLock != 0) {
            vm.prank(safe);
            returned = factory.revoke(A);
            assertEq(returned, secondLock);
        }
        vm.prank(alice);
        assertEq(a.release(), firstLock - secondLock);
        assertEq(core.balanceOf(address(a)), secondLock - returned);
        vm.warp(END + 1);
        vm.prank(alice);
        assertEq(a.release(), secondLock - returned);
        assertEq(a.vested(), amount - returned);
        assertEq(a.releasable(), 0);
        assertEq(core.balanceOf(address(a)), 0);
        assertEq(core.balanceOf(safe), returned);
        assertEq(core.balanceOf(alice), amount + extra - returned);
        Grant.Summary memory row = a.summary();
        assertEq(row.totalReleased + row.amountReturned, amount + extra);
    }
}
