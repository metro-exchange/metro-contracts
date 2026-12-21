// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Factory, Grant} from "./VestingTestBase.sol";

contract EventsTest is VestingTestBase {
    function test_FactoryEmitsGrantIdentityAndRecoveryChanges() public {
        stake(36_000 ether);
        address predicted = vm.computeCreateAddress(address(factory), vm.getNonce(address(factory)));
        vm.prank(safe);
        vm.expectEmit(address(factory));
        emit Factory.GrantCreated(A, predicted, alice, 36_000 ether, START, CLIFF, END);
        address grant = factory.create(A, alice, 36_000 ether, START);
        vm.startPrank(alice);
        vm.expectEmit(address(factory));
        emit Factory.RecoveryProposed(A, grant, operator, alice);
        factory.proposeBeneficiary(A, operator);
        vm.expectEmit(address(factory));
        emit Factory.RecoveryCancelled(A, grant, operator);
        factory.cancelRecovery(A);
        factory.proposeBeneficiary(A, bob);
        vm.stopPrank();
        vm.prank(bob);
        vm.expectEmit(address(factory));
        emit Factory.BeneficiaryChanged(A, alice, bob, grant);
        factory.acceptBeneficiary(A);
        vm.warp(CLIFF);
        vm.prank(safe);
        vm.expectEmit(address(factory));
        emit Factory.GrantRevoked(A, grant, safe, 30_000 ether);
        factory.revoke(A);
    }

    function test_GrantEmitsBeneficiaryAmountsAndPreference() public {
        Grant a = fund(1000 ether);
        configureAdapter();
        deposit(1e6);
        vm.startPrank(alice);
        vm.expectEmit(address(a));
        emit Grant.RewardsClaimed(A, alice, 1e6);
        a.claimRewards();
        vm.expectEmit(address(a));
        emit Grant.AutocompoundUpdated(A, alice, true);
        a.enableAutocompound();
        vm.stopPrank();
        deposit(2e6);
        vm.startPrank(alice);
        vm.expectEmit(address(a));
        emit Grant.Compounded(A, alice, 2 ether);
        a.autocompound(2 ether, START + 15, "");
        vm.expectEmit(address(a));
        emit Grant.Released(A, alice, 2 ether);
        a.release();
        vm.expectEmit(address(a));
        emit Grant.AutocompoundUpdated(A, alice, false);
        a.disableAutocompound();
        vm.stopPrank();
    }
}
