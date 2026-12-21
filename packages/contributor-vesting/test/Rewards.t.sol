// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant, XMetroCore} from "./VestingTestBase.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

contract RewardsTest is VestingTestBase {
    function test_EarnsFromFundingEvenBeforeStartAndForwardsAllUSDC() public {
        stake(1000 ether);
        Grant a = create(A, alice, 1000 ether, START + 10 days);
        deposit(1e6);
        usdc.mint(address(a), 21);
        vm.startPrank(alice);
        assertEq(a.claimRewards(), 1e6 + 21);
        assertEq(a.claimRewards(), 0);
        vm.stopPrank();
        assertEq(usdc.balanceOf(alice), 1e6 + 21);
        assertEq(usdc.balanceOf(address(a)), 0);
        assertEq(core.claimable(address(a)), 0);
        assertEq(a.locked(), 1000 ether);
    }

    function test_ReleasedSharesEarnForWalletWhilePriorRewardsStayWithGrant() public {
        Grant a = fund(36_000 ether);
        deposit(36e6);
        vm.warp(CLIFF);
        vm.prank(alice);
        a.release();
        deposit(36e6);
        vm.warp(END);
        vm.prank(alice);
        a.release();
        assertEq(core.balanceOf(address(a)), 0);
        deposit(36e6);
        assertEq(core.claimable(alice), 42e6);
        vm.prank(alice);
        assertEq(a.claimRewards(), 66e6);
        assertEq(usdc.balanceOf(alice), 66e6);
    }

    function test_OnlyBeneficiaryCanClaimOrControlCompounding() public {
        Grant a = fund(1000 ether);
        deposit(1e6);
        vm.startPrank(safe);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.claimRewards();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.enableAutocompound();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.disableAutocompound();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.autocompound(1, START + 30, "");
        vm.stopPrank();
        assertEq(core.claimable(address(a)), 1e6);
    }

    function test_ManualCompoundForwardsTermsAndOnlyExtraSharesCanBeReleased() public {
        Grant a = fund(1000 ether);
        configureAdapter();
        deposit(5e6);
        vm.startPrank(alice);
        vm.expectRevert();
        a.autocompound(5 ether + 1, START + 30, hex"deadbeef");
        assertEq(core.claimable(address(a)), 5e6);
        vm.expectCall(address(core), abi.encodeCall(core.autocompound, (5 ether, START + 30, hex"deadbeef")));
        assertEq(a.autocompound(5 ether, START + 30, hex"deadbeef"), 5 ether);
        assertFalse(a.autocompoundEnabled());
        assertEq(a.claimRewards(), 0);
        assertEq(a.locked(), 1000 ether);
        assertEq(a.release(), 5 ether);
        assertEq(a.release(), 0);
        vm.stopPrank();
        assertEq(core.balanceOf(alice), 5 ether);
        assertEq(core.balanceOf(address(a)), 1000 ether);
    }

    function test_OperatorUsesGrantConsentIndependentOfOtherGrantsAndPersonalWallet() public {
        stake(2000 ether);
        Grant a = create(A, alice, 1000 ether, START);
        Grant b = create(B, alice, 1000 ether, START);
        configureAdapter();
        assertFalse(a.autocompoundEnabled());
        vm.startPrank(alice);
        core.enableAutocompound();
        a.enableAutocompound();
        vm.stopPrank();
        assertTrue(core.autocompoundEnabled(address(a)));
        assertFalse(b.autocompoundEnabled());

        deposit(2e6);
        address[] memory accounts = new address[](2);
        accounts[0] = address(a);
        accounts[1] = address(b);
        vm.prank(operator);
        assertEq(core.autocompoundBatch(accounts, 1 ether, START + 30, ""), 1 ether);
        assertEq(a.releasable(), 1 ether);
        assertEq(core.claimable(address(b)), 1e6);

        deposit(2_001_000);
        vm.startPrank(alice);
        assertEq(a.claimRewards(), 1_001_000);
        assertTrue(a.autocompoundEnabled());
        b.enableAutocompound();
        a.disableAutocompound();
        vm.stopPrank();
        assertFalse(a.autocompoundEnabled());
        assertTrue(b.autocompoundEnabled());
        assertTrue(core.autocompoundEnabled(alice));

        deposit(2_001_000);
        vm.prank(operator);
        assertEq(core.autocompoundBatch(accounts, 3 ether, START + 30, ""), 3 ether);
        assertEq(b.releasable(), 3 ether);
        vm.prank(alice);
        assertEq(a.claimRewards(), 1_001_000);
    }

    function test_EnableRefreshesStaleStrategyEvenWhenFlagIsTrue() public {
        Grant a = fund(1000 ether);
        configureAdapter();
        vm.prank(alice);
        a.enableAutocompound();
        deposit(1e6);
        configureAdapter();
        assertTrue(a.autocompoundEnabled());
        address[] memory accounts = new address[](1);
        accounts[0] = address(a);
        vm.prank(operator);
        vm.expectRevert(XMetroCore.NoRewards.selector);
        core.autocompoundBatch(accounts, 1, START + 30, "");
        vm.prank(alice);
        a.enableAutocompound();
        vm.prank(operator);
        assertEq(core.autocompoundBatch(accounts, 1, START + 30, ""), 1 ether);
        assertEq(a.releasable(), 1 ether);
    }

    function test_PauseAllowsOptOutAndEmergencyPayoutWhileScheduleContinues() public {
        stake(2000 ether);
        Grant a = create(A, alice, 1000 ether, START);
        configureAdapter();
        vm.prank(alice);
        a.enableAutocompound();
        deposit(2e6);
        core.pause();
        vm.prank(safe);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        factory.create(B, bob, 1000 ether, START);
        vm.warp(CLIFF);
        vm.startPrank(alice);
        assertEq(a.claimRewards(), 0);
        assertEq(core.claimable(address(a)), 1e6);
        a.disableAutocompound();
        assertFalse(a.autocompoundEnabled());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        a.enableAutocompound();
        vm.expectRevert(Pausable.EnforcedPause.selector);
        a.autocompound(1, CLIFF + 10, "");
        vm.expectRevert(Pausable.EnforcedPause.selector);
        a.release();
        vm.stopPrank();
        assertEq(a.summary().totalReleased, 0);
        assertEq(a.releasable(), uint256(1000 ether) / 6);

        address[] memory accounts = new address[](1);
        accounts[0] = address(a);
        assertEq(core.emergencyDistribute(accounts), 1e6);
        vm.prank(alice);
        assertEq(a.claimRewards(), 1e6);
        assertEq(usdc.balanceOf(alice), 1e6);
        core.unpause();
        vm.prank(alice);
        assertEq(a.release(), uint256(1000 ether) / 6);
    }

    function test_FailedUSDCTransferLeavesRewardsClaimable() public {
        Grant a = fund(1000 ether);
        deposit(1e6);
        vm.mockCall(address(usdc), abi.encodeCall(usdc.transfer, (alice, 1e6)), abi.encode(false));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(usdc)));
        a.claimRewards();
        assertEq(core.claimable(address(a)), 1e6);
        assertEq(usdc.balanceOf(address(a)), 0);
        vm.clearMockedCalls();
        vm.prank(alice);
        assertEq(a.claimRewards(), 1e6);
    }

    function test_RewardsAtZeroSharesCanStillCompoundAndRelease() public {
        Grant a = fund(1000 ether);
        configureAdapter();
        deposit(1e6);
        vm.prank(safe);
        factory.revoke(A);
        assertEq(core.balanceOf(address(a)), 0);
        vm.startPrank(alice);
        assertEq(a.autocompound(1 ether, START + 10, ""), 1 ether);
        assertEq(a.release(), 1 ether);
        vm.stopPrank();
        assertEq(a.vested(), 0);
        assertEq(a.summary().totalReleased, 1 ether);
        assertEq(core.balanceOf(alice), 1 ether);
    }
}
