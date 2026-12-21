// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant, Factory} from "./VestingTestBase.sol";
import {Schedule, TimeUnit} from "../src/VestingSchedule.sol";

contract ReleaseTest is VestingTestBase {
    function test_EthereumBoundariesAndRepeatedClaims() public {
        Grant a = fund(36_000 ether);
        vm.startPrank(alice);
        vm.warp(CLIFF - 1);
        assertEq(a.release(), 0);
        assertEq(a.locked(), 36_000 ether);
        vm.warp(CLIFF);
        assertEq(a.vested(), 6_000 ether);
        assertEq(a.release(), 6_000 ether);
        assertEq(a.release(), 0);
        vm.warp(CLIFF + 1);
        assertEq(a.releasable(), uint256(30_000 ether) / (END - CLIFF));
        vm.warp((CLIFF + END) / 2);
        assertEq(a.release(), 15_000 ether);
        vm.warp(END - 1);
        assertGt(a.locked(), 0);
        vm.warp(END);
        assertEq(a.release(), 15_000 ether);
        vm.warp(END + 1);
        assertEq(a.release(), 0);
        vm.stopPrank();
        assertEq(a.summary().totalReleased, 36_000 ether);
        assertEq(core.balanceOf(alice), 36_000 ether);
        assertEq(metro.balanceOf(alice), 0);
        assertEq(core.balanceOf(address(a)), 0);
    }

    function test_BaseRehearsal() public {
        factory = new Factory(safe, address(core), baseSchedule());
        Grant a = fund(3600 ether);
        vm.startPrank(alice);
        vm.warp(START + 359);
        assertEq(a.release(), 0);
        vm.warp(START + 360);
        assertEq(a.release(), 600 ether);
        vm.warp(START + 361);
        assertEq(a.releasable(), uint256(3000 ether) / 720);
        vm.warp(START + 720);
        assertEq(a.release(), 1500 ether);
        vm.warp(START + 1079);
        assertEq(a.vested(), 600 ether + uint256(3000 ether) * 719 / 720);
        vm.stopPrank();

        vm.warp(START + 1080);
        vm.startPrank(safe);
        vm.expectRevert(Grant.NothingLocked.selector);
        factory.revoke(A);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.release();
        vm.stopPrank();
        assertEq(core.balanceOf(safe), 0);
        vm.startPrank(alice);
        assertEq(a.release(), 1500 ether);
        vm.warp(START + 1081);
        assertEq(a.release(), 0);
        assertEq(core.balanceOf(alice), 3600 ether);
        vm.stopPrank();
    }

    function test_CustomFractionRoundsDownThenPaysLastUnit() public {
        factory = new Factory(safe, address(core), Schedule(TimeUnit.Seconds, 3, 10, 2, 7));
        Grant a = fund(17);
        vm.startPrank(alice);
        vm.warp(START + 3);
        assertEq(a.release(), 4);
        vm.warp(START + 8);
        assertEq(a.release(), 6);
        vm.warp(START + 12);
        assertEq(a.release(), 5);
        vm.warp(START + 13);
        assertEq(a.release(), 2);
        vm.stopPrank();
    }

    function test_LateFundingAndAddedSharesDoNotRestartSchedule() public {
        vm.warp(CLIFF);
        Grant a = fund(36_000 ether);
        stake(17 ether);
        vm.prank(safe);
        assertTrue(core.transfer(address(a), 17 ether));
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.release();
        vm.prank(alice);
        assertEq(a.release(), 6017 ether);
        assertEq(a.locked(), 30_000 ether);
        assertEq(core.balanceOf(address(a)), 30_000 ether);
    }

    function test_ShortfallDoesNotPayFromLockedPrincipal() public {
        Grant a = fund(36_000 ether);
        vm.mockCall(address(core), abi.encodeCall(core.balanceOf, (address(a))), abi.encode(35_999 ether));
        vm.prank(alice);
        vm.expectRevert(Grant.Shortfall.selector);
        a.release();
        vm.clearMockedCalls();
        assertEq(a.summary().totalReleased, 0);
    }
}
