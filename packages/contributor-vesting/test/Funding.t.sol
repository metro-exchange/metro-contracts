// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Factory, Grant} from "./VestingTestBase.sol";
import {VestingSchedule, Schedule, TimeUnit} from "../src/VestingSchedule.sol";

contract FundingTest is VestingTestBase {
    function test_StakeOnceAndFundDirectlyWithoutMovingPastUsdc() public {
        stake(48_000 ether);
        deposit(48e6);
        Grant a = create(A, alice, 36_000 ether, START);
        Grant b = create(B, alice, 12_000 ether, 1_800_532_800);
        assertNotEq(address(a), address(b));
        assertEq(core.balanceOf(address(a)), 36_000 ether);
        assertEq(core.balanceOf(address(b)), 12_000 ether);
        assertEq(core.balanceOf(safe), 0);
        assertEq(core.balanceOf(address(factory)), 0);
        assertEq(metro.allowance(safe, address(core)), 0);
        assertEq(core.allowance(safe, address(factory)), 0);
        assertEq(core.claimable(safe), 48e6);
        assertEq(core.claimable(address(a)), 0);
        deposit(48e6);
        assertEq(core.claimable(address(a)), 36e6);
        assertEq(core.claimable(address(b)), 12e6);
        assertEq(factory.grantById(A), address(a));
        assertEq(factory.grantIdOf(address(b)), B);
        assertEq(factory.grantCount(alice), 2);
        assertEq(factory.grantAt(alice, 0), address(a));
        assertEq(factory.grantAt(alice, 1), address(b));
        Grant.Summary memory row = factory.grantSummary(A);
        assertEq(row.grant, address(a));
        assertEq(row.beneficiary, alice);
        assertEq(row.id, A);
        assertEq(row.allocation, 36_000 ether);
        assertEq(row.start, START);
        assertEq(a.cliff(), CLIFF);
        assertEq(a.end(), END);
        assertEq(b.cliff(), 1_816_171_200);
    }

    function test_ConstructorRejectsMissingBindings() public {
        Schedule memory rules = ethereumSchedule();
        vm.expectRevert(Factory.InvalidAddress.selector);
        new Factory(address(0), address(core), rules);
        vm.expectRevert(Factory.InvalidAddress.selector);
        new Factory(safe, address(0), rules);
        vm.expectRevert(Factory.InvalidAddress.selector);
        new Factory(safe, bob, rules);
    }

    function test_ConstructorRejectsInvalidLengthsAndFractions() public {
        invalid(Schedule(TimeUnit.Seconds, 0, 5, 1, 6));
        invalid(Schedule(TimeUnit.CalendarMonths, 5, 0, 1, 6));
        invalid(Schedule(TimeUnit.CalendarMonths, 6, 30, 0, 6));
        invalid(Schedule(TimeUnit.Seconds, 1, 3, 5, 0));
        invalid(Schedule(TimeUnit.Seconds, 1, 3, 5, 5));
        invalid(Schedule(TimeUnit.Seconds, 1, 3, 6, 5));
        invalid(Schedule(TimeUnit.Seconds, type(uint64).max, 5, 1, 2));
        invalid(Schedule(TimeUnit.CalendarMonths, type(uint64).max, 5, 1, 2));
    }

    function invalid(Schedule memory rules) internal {
        vm.expectRevert();
        new Factory(safe, address(core), rules);
    }

    function test_PreviewUsesDeployedRulesAndRejectsBadTimestamps() public {
        Schedule memory current = factory.schedule();
        assertEq(uint8(current.unit), uint8(TimeUnit.CalendarMonths));
        assertEq(current.cliffLength, 6);
        assertEq(current.linearLength, 30);
        assertEq(current.unlockNumerator, 1);
        assertEq(current.unlockDenominator, 6);
        (uint64 cliff, uint64 end) = factory.previewSchedule(START);
        assertEq(cliff, CLIFF);
        assertEq(end, END);
        vm.expectRevert(VestingSchedule.InvalidDates.selector);
        factory.previewSchedule(0);
        vm.expectRevert(VestingSchedule.InvalidDates.selector);
        factory.previewSchedule(type(uint64).max);
        Factory other = new Factory(safe, address(core), baseSchedule());
        vm.expectRevert(VestingSchedule.InvalidDates.selector);
        other.previewSchedule(type(uint64).max - 1079);
    }

    function test_AdminOnlyAndRejectsInvalidOrReusedTerms() public {
        stake(2 ether);
        vm.expectRevert(Factory.OnlyAdmin.selector);
        factory.create(A, alice, 1 ether, START);
        vm.startPrank(safe);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.create(0, alice, 1 ether, START);
        vm.expectRevert(Factory.InvalidAllocation.selector);
        factory.create(A, alice, 0, START);
        vm.expectRevert(VestingSchedule.InvalidDates.selector);
        factory.create(A, alice, 1 ether, 0);
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.create(A, address(0), 1 ether, START);
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.create(A, safe, 1 ether, START);
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.create(A, address(factory), 1 ether, START);
        address a = factory.create(A, alice, 1 ether, START);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.create(A, bob, 1 ether, START);
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.create(B, a, 1 ether, START);
        vm.stopPrank();
        assertEq(core.balanceOf(safe), 1 ether);
        assertEq(factory.grantCount(alice), 1);
        assertEq(factory.grantById(B), address(0));
    }

    function test_FailedFundingDoesNotConsumeIdOrAllowance() public {
        stake(10 ether);
        vm.startPrank(safe);
        vm.expectRevert();
        factory.create(A, alice, 11 ether, START);
        assertEq(factory.grantById(A), address(0));
        assertEq(factory.grantCount(alice), 0);
        assertEq(core.allowance(safe, address(factory)), 10 ether);
        address grant = factory.create(A, alice, 10 ether, START);
        vm.stopPrank();
        assertEq(factory.grantAt(alice, 0), grant);
        assertEq(core.balanceOf(grant), 10 ether);
    }

    function test_InexactFundingRevertsEvenIfTokenReportsSuccess() public {
        stake(1 ether);
        vm.mockCall(address(core), abi.encodeWithSelector(core.transferFrom.selector), abi.encode(true));
        vm.prank(safe);
        vm.expectRevert(Factory.FundingMismatch.selector);
        factory.create(A, alice, 1 ether, START);
        vm.clearMockedCalls();
        assertEq(factory.grantById(A), address(0));
        assertEq(factory.grantCount(alice), 0);
        assertEq(core.balanceOf(safe), 1 ether);
        assertEq(core.balanceOf(address(create(A, alice, 1 ether, START))), 1 ether);
    }

    function test_RejectsMissingOrSelfReferentialRewardToken() public {
        vm.mockCall(address(core), abi.encodeCall(core.rewardToken, ()), abi.encode(bob));
        vm.expectRevert(Factory.InvalidAddress.selector);
        new Factory(safe, address(core), ethereumSchedule());
        vm.mockCall(address(core), abi.encodeCall(core.rewardToken, ()), abi.encode(address(core)));
        vm.expectRevert(Factory.InvalidAddress.selector);
        new Factory(safe, address(core), ethereumSchedule());
    }

    function test_PrefundingCountsAsExtraAndGrantCannotBeItsOwnBeneficiary() public {
        stake(101 ether);
        address predicted = vm.computeCreateAddress(address(factory), vm.getNonce(address(factory)));
        vm.startPrank(safe);
        assertTrue(core.transfer(predicted, 1 ether));
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.create(A, predicted, 100 ether, START);
        Grant a = Grant(factory.create(A, alice, 100 ether, START));
        vm.stopPrank();
        assertEq(address(a), predicted);
        assertEq(a.locked(), 100 ether);
        assertEq(a.releasable(), 1 ether);
    }
}
