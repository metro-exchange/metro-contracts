// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant, Factory, MockXMetroDeFiAdapter} from "./VestingTestBase.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

contract RevocationTest is VestingTestBase {
    function test_SafeCannotRedirectOrClaimVestedSharesAndRewardsAfterRevocation() public {
        Grant a = fund(36_000 ether);
        deposit(36e6);
        vm.warp(CLIFF);
        vm.startPrank(safe);
        assertEq(factory.revoke(A), 30_000 ether);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.proposeBeneficiary(A, bob);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.release();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.claimRewards();
        vm.stopPrank();

        vm.warp(END + 1 days);
        vm.startPrank(alice);
        assertEq(a.release(), 6000 ether);
        assertEq(a.claimRewards(), 36e6);
        vm.stopPrank();
        assertEq(core.balanceOf(alice), 6000 ether);
        assertEq(usdc.balanceOf(alice), 36e6);
        assertEq(core.balanceOf(safe), 30_000 ether);
    }

    function test_BeforeCliffReturnsAllPrincipalButKeepsPendingAndHeldUSDC() public {
        Grant a = fund(36_000 ether);
        deposit(36e6);
        usdc.mint(address(a), 23);
        vm.warp(CLIFF - 1);
        vm.prank(safe);
        assertEq(factory.revoke(A), 36_000 ether);
        Grant.Summary memory row = a.summary();
        assertEq(row.revokedAt, CLIFF - 1);
        assertEq(row.amountReturned, 36_000 ether);
        assertEq(core.balanceOf(safe), 36_000 ether);
        assertEq(core.balanceOf(address(a)), 0);
        deposit(36e6);
        vm.warp(END);
        assertEq(a.vested(), 0);
        assertEq(a.locked(), 0);
        assertEq(core.claimable(safe), 36e6);
        vm.startPrank(alice);
        assertEq(a.release(), 0);
        assertEq(a.claimRewards(), 36e6 + 23);
        vm.stopPrank();
    }

    function test_CliffRevocationLeavesAllVestedAndCompoundedSharesAndOtherGrantsAlone() public {
        stake(48_000 ether);
        Grant a = create(A, alice, 36_000 ether, START);
        Grant b = create(B, alice, 12_000 ether, 1_800_532_800);
        configureAdapter();
        MockXMetroDeFiAdapter(core.deFiAdapter()).setRate(100e12, 6);
        deposit(48e6);
        vm.startPrank(alice);
        a.enableAutocompound();
        assertEq(a.autocompound(600 ether, START + 10, ""), 600 ether);
        vm.stopPrank();
        vm.warp(CLIFF);
        assertEq(a.releasable(), 6600 ether);
        vm.prank(safe);
        assertEq(factory.revoke(A), 30_000 ether);
        assertEq(a.locked(), 0);
        assertEq(a.vested(), 6000 ether);
        assertTrue(a.autocompoundEnabled());
        assertEq(a.releasable(), 6600 ether);
        assertEq(core.balanceOf(safe), 30_000 ether);
        assertEq(b.releasable(), 0);
        assertEq(b.locked(), 12_000 ether);
        assertEq(core.claimable(address(b)), 12e6);
        vm.warp(1_816_171_200);
        assertEq(b.releasable(), 2000 ether);
        vm.warp(END + 1 days);
        assertEq(a.vested(), 6000 ether);
        vm.prank(alice);
        assertEq(a.release(), 6600 ether);
        assertEq(a.summary().totalReleased, 6600 ether);
        assertEq(core.balanceOf(address(a)), 0);
    }

    function test_PreviousReleasesStayPaidAndVestingFreezesAtRevocation() public {
        factory = new Factory(safe, address(core), baseSchedule());
        Grant a = fund(3600 ether);
        vm.warp(START + 360);
        vm.prank(alice);
        assertEq(a.release(), 600 ether);
        vm.warp(START + 720);
        vm.prank(safe);
        assertEq(factory.revoke(A), 1500 ether);
        vm.warp(START + 1080);
        assertEq(a.vested(), 2100 ether);
        assertEq(a.releasable(), 1500 ether);
        vm.prank(alice);
        assertEq(a.release(), 1500 ether);
        assertEq(a.summary().totalReleased, 2100 ether);
        assertEq(core.balanceOf(safe), 1500 ether);
    }

    function test_RejectsUnauthorizedUnknownRepeatedAndCompletedRevocations() public {
        stake(2000 ether);
        Grant a = create(A, alice, 1000 ether, START);
        create(B, bob, 1000 ether, START);
        vm.expectRevert(Factory.OnlyAdmin.selector);
        factory.revoke(A);
        vm.startPrank(safe);
        vm.expectRevert(Grant.OnlyFactory.selector);
        a.revoke(safe);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.revoke("unknown");
        factory.revoke(A);
        vm.expectRevert(Grant.NothingLocked.selector);
        factory.revoke(A);
        vm.warp(END);
        vm.expectRevert(Grant.NothingLocked.selector);
        factory.revoke(B);
        vm.stopPrank();
    }

    function test_RevocationRollsBackOnPauseOrShortfall() public {
        Grant a = fund(1000 ether);
        core.pause();
        vm.prank(safe);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        factory.revoke(A);
        core.unpause();
        vm.mockCall(address(core), abi.encodeCall(core.balanceOf, (address(a))), abi.encode(0));
        vm.prank(safe);
        vm.expectRevert(Grant.Shortfall.selector);
        factory.revoke(A);
        vm.clearMockedCalls();
        Grant.Summary memory row = a.summary();
        assertEq(row.revokedAt, 0);
        assertEq(row.amountReturned, 0);
        assertEq(row.locked, 1000 ether);
        assertEq(core.balanceOf(address(a)), 1000 ether);
    }
}
