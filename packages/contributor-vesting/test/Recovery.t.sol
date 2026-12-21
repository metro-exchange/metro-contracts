// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant, Factory} from "./VestingTestBase.sol";

contract RecoveryTest is VestingTestBase {
    function test_AcceptanceMovesOnlyOneGrantAndKeepsItsUnpaidAssetsAndSettings() public {
        stake(48_000 ether);
        Grant a = create(A, alice, 36_000 ether, START);
        Grant b = create(B, alice, 12_000 ether, START);
        configureAdapter();
        deposit(48e6);
        vm.prank(alice);
        factory.proposeBeneficiary(A, bob);
        assertEq(a.pendingBeneficiary(), bob);
        assertEq(a.beneficiary(), alice);
        assertEq(factory.grantCount(bob), 0);
        vm.prank(bob);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.claimRewards();
        vm.prank(alice);
        a.enableAutocompound();

        vm.warp(CLIFF);
        vm.prank(bob);
        factory.acceptBeneficiary(A);
        assertEq(factory.grantById(A), address(a));
        assertEq(factory.grantIdOf(address(a)), A);
        assertEq(factory.grantCount(alice), 1);
        assertEq(factory.grantAt(alice, 0), address(b));
        assertEq(factory.grantCount(bob), 1);
        assertEq(factory.grantAt(bob, 0), address(a));
        assertEq(a.beneficiary(), bob);
        assertEq(a.pendingBeneficiary(), address(0));
        assertTrue(a.autocompoundEnabled());
        assertEq(a.cliff(), CLIFF);
        assertEq(a.locked(), 30_000 ether);
        assertEq(b.beneficiary(), alice);
        assertEq(core.claimable(address(b)), 12e6);

        vm.startPrank(alice);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.proposeBeneficiary(A, operator);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.disableAutocompound();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.release();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        a.claimRewards();
        vm.stopPrank();
        vm.startPrank(bob);
        vm.expectRevert(Factory.NotPendingBeneficiary.selector);
        factory.acceptBeneficiary(A);
        a.disableAutocompound();
        assertEq(a.claimRewards(), 36e6);
        assertEq(a.release(), 6000 ether);
        vm.stopPrank();
        assertEq(core.balanceOf(bob), 6000 ether);
        assertEq(usdc.balanceOf(bob), 36e6);
    }

    function test_SafeCannotChooseOrCancelTheContributorsReplacementWallet() public {
        Grant a = fund(1 ether);
        vm.prank(safe);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.proposeBeneficiary(A, operator);
        vm.prank(alice);
        factory.proposeBeneficiary(A, bob);

        vm.startPrank(safe);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.proposeBeneficiary(A, operator);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.cancelRecovery(A);
        vm.expectRevert(Factory.NotPendingBeneficiary.selector);
        factory.acceptBeneficiary(A);
        vm.stopPrank();
        vm.prank(bob);
        factory.acceptBeneficiary(A);
        assertEq(a.beneficiary(), bob);
    }

    function test_BeneficiaryCanReplaceAndCancelAProposal() public {
        Grant a = fund(1 ether);
        vm.startPrank(alice);
        factory.proposeBeneficiary(A, bob);
        factory.proposeBeneficiary(A, operator);
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert(Factory.NotPendingBeneficiary.selector);
        factory.acceptBeneficiary(A);
        assertEq(a.pendingBeneficiary(), operator);
        vm.prank(alice);
        factory.cancelRecovery(A);
        vm.prank(alice);
        vm.expectRevert(Factory.NoPendingRecovery.selector);
        factory.cancelRecovery(A);
        vm.prank(operator);
        vm.expectRevert(Factory.NotPendingBeneficiary.selector);
        factory.acceptBeneficiary(A);
        assertEq(a.pendingBeneficiary(), address(0));
        assertEq(a.beneficiary(), alice);
    }

    function test_ContributorWalletChangeAfterRevocationPreservesEarlierPayoutsAndFrozenVesting() public {
        factory = new Factory(safe, address(core), baseSchedule());
        Grant a = fund(3600 ether);
        configureAdapter();
        deposit(36e6);
        vm.warp(START + 360);
        vm.prank(alice);
        a.release();
        vm.warp(START + 720);
        vm.prank(safe);
        factory.revoke(A);
        changeWallet(A, alice, bob);
        vm.warp(START + 1080);
        Grant.Summary memory row = a.summary();
        assertEq(row.revokedAt, START + 720);
        assertEq(row.amountReturned, 1500 ether);
        assertEq(row.vested, 2100 ether);
        assertEq(core.balanceOf(alice), 600 ether);
        assertEq(factory.grantCount(alice), 0);
        vm.startPrank(bob);
        a.enableAutocompound();
        assertEq(a.release(), 1500 ether);
        assertEq(a.claimRewards(), 36e6);
        vm.stopPrank();
        assertEq(a.summary().totalReleased, 2100 ether);
        assertTrue(a.autocompoundEnabled());
    }

    function test_RepeatedMovesKeepWalletIndexesCorrect() public {
        stake(4 ether);
        Grant a = create(A, alice, 1 ether, START);
        Grant b = create(B, alice, 1 ether, START);
        Grant c = create("C", alice, 1 ether, START);
        Grant d = create("D", bob, 1 ether, START);
        changeWallet(B, alice, bob);
        assertEq(factory.grantAt(alice, 1), address(c));
        changeWallet("C", alice, bob);
        changeWallet("D", bob, alice);
        changeWallet(B, bob, alice);
        assertEq(factory.grantCount(alice), 3);
        assertEq(factory.grantAt(alice, 0), address(a));
        assertEq(factory.grantAt(alice, 1), address(d));
        assertEq(factory.grantAt(alice, 2), address(b));
        assertEq(factory.grantCount(bob), 1);
        assertEq(factory.grantAt(bob, 0), address(c));

        changeWallet("D", alice, bob);
        assertEq(factory.grantCount(alice), 2);
        assertEq(factory.grantAt(alice, 0), address(a));
        assertEq(factory.grantAt(alice, 1), address(b));
        assertEq(factory.grantCount(bob), 2);
        assertEq(factory.grantAt(bob, 0), address(c));
        assertEq(factory.grantAt(bob, 1), address(d));
    }

    function test_WalletChangeRequiresCurrentBeneficiaryAndValidWalletsAndIds() public {
        Grant a = fund(1 ether);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.proposeBeneficiary(A, bob);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        factory.cancelRecovery(A);
        vm.startPrank(alice);
        vm.expectRevert(Grant.OnlyFactory.selector);
        a.setPendingBeneficiary(bob);
        vm.expectRevert(Grant.OnlyFactory.selector);
        a.acceptBeneficiary();
        vm.expectRevert(Factory.InvalidId.selector);
        factory.proposeBeneficiary(B, bob);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.cancelRecovery(B);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.acceptBeneficiary(B);
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.proposeBeneficiary(A, address(0));
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.proposeBeneficiary(A, address(factory));
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.proposeBeneficiary(A, address(a));
        vm.expectRevert(Factory.InvalidBeneficiary.selector);
        factory.proposeBeneficiary(A, alice);
        vm.stopPrank();
    }

    function changeWallet(bytes32 id, address current, address next) internal {
        vm.prank(current);
        factory.proposeBeneficiary(id, next);
        vm.prank(next);
        factory.acceptBeneficiary(id);
    }
}
