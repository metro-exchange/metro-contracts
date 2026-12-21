// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {VestingTestBase, Grant, Factory} from "./VestingTestBase.sol";

contract RegistryTest is VestingTestBase {
    function test_SummaryMatchesLiveStateAfterPayoutAndWhileRecoveryPending() public {
        Grant a = fund(36_000 ether);
        configureAdapter();
        vm.prank(alice);
        a.enableAutocompound();
        deposit(36e6);
        vm.warp(CLIFF);
        vm.prank(alice);
        a.release();
        usdc.mint(address(a), 321);
        vm.prank(alice);
        factory.proposeBeneficiary(A, bob);
        vm.warp((CLIFF + END) / 2);
        Grant.Summary memory row = factory.grantSummary(A);
        assertEq(row.id, A);
        assertEq(row.grant, address(a));
        assertEq(row.beneficiary, alice);
        assertEq(row.pendingBeneficiary, bob);
        assertEq(row.start, START);
        assertEq(row.cliff, CLIFF);
        assertEq(row.end, END);
        assertEq(uint8(row.status), uint8(Grant.Status.Active));
        assertEq(row.revokedAt, 0);
        assertEq(row.amountReturned, 0);
        assertEq(row.allocation, 36_000 ether);
        assertEq(row.vested, 21_000 ether);
        assertEq(row.locked, 15_000 ether);
        assertEq(row.releasable, 15_000 ether);
        assertEq(row.totalReleased, 6000 ether);
        assertEq(row.pendingUSDC, 36e6);
        assertEq(row.heldUSDC, 321);
        assertTrue(row.autocompoundEnabled);
        (Grant.Summary[] memory rows,,) = factory.listGrants(0, 50, Factory.Filter.All);
        assertEq(abi.encode(row), abi.encode(rows[0]));

        vm.prank(safe);
        factory.revoke(A);
        vm.prank(bob);
        factory.acceptBeneficiary(A);
        vm.warp(END);
        row = factory.grantSummary(A);
        assertEq(uint8(row.status), uint8(Grant.Status.Revoked));
        assertEq(row.revokedAt, (CLIFF + END) / 2);
        assertEq(row.amountReturned, 15_000 ether);
        assertEq(row.vested, 21_000 ether);
        assertEq(row.locked, 0);
        assertEq(row.releasable, 15_000 ether);
        assertEq(row.beneficiary, bob);
        assertEq(row.pendingBeneficiary, address(0));
        assertEq(row.pendingUSDC, 36e6);
    }

    function test_ScanAdvancesByInspectedEntriesEvenIfNoneMatch() public {
        factory = new Factory(safe, address(core), baseSchedule());
        uint64 now_ = START + 2000;
        vm.warp(now_);
        stake(4 ether);
        Grant completed = create(A, alice, 1 ether, START);
        create(B, bob, 1 ether, now_ + 1);
        Grant active = create("C", bob, 1 ether, now_);
        Grant revoked = create("D", alice, 1 ether, now_ - 100);
        vm.prank(safe);
        factory.revoke("D");
        configureAdapter();
        vm.startPrank(alice);
        completed.enableAutocompound();
        completed.release();
        revoked.enableAutocompound();
        vm.stopPrank();

        (Grant.Summary[] memory rows, uint256 next, uint256 total) = factory.listGrants(0, 2, Factory.Filter.Active);
        assertEq(rows.length, 0);
        assertEq(next, 2);
        assertEq(total, 4);
        (rows, next, total) = factory.listGrants(next, 50, Factory.Filter.Active);
        assertEq(rows.length, 1);
        assertEq(rows[0].grant, address(active));
        assertEq(next, 4);
        assertEq(total, 4);
        (rows, next, total) = factory.listGrants(next, 1, Factory.Filter.All);
        assertEq(rows.length, 0);
        assertEq(next, total);

        (rows,,) = factory.listGrants(0, 50, Factory.Filter.All);
        assertEq(rows.length, 4);
        assertEq(uint8(rows[0].status), uint8(Grant.Status.Completed));
        assertEq(uint8(rows[1].status), uint8(Grant.Status.Scheduled));
        assertEq(uint8(rows[2].status), uint8(Grant.Status.Active));
        assertEq(uint8(rows[3].status), uint8(Grant.Status.Revoked));
        (rows,,) = factory.listGrants(0, 50, Factory.Filter.AutoEnabled);
        assertEq(rows.length, 2);
        assertEq(rows[0].grant, address(completed));
        assertEq(rows[1].grant, address(revoked));

        vm.prank(alice);
        revoked.disableAutocompound();
        (rows,,) = factory.listGrants(0, 50, Factory.Filter.AutoEnabled);
        assertEq(rows.length, 1);
        assertEq(rows[0].id, A);
        vm.warp(now_ + 1);
        (rows,,) = factory.listGrants(0, 50, Factory.Filter.Active);
        assertEq(rows.length, 2);
        assertEq(rows[0].id, B);
        vm.warp(now_ + 1080);
        (rows,,) = factory.listGrants(0, 50, Factory.Filter.Active);
        assertEq(rows.length, 1);
        assertEq(rows[0].id, B);
    }

    function test_EmptyRegistryInvalidLimitsAndUnknownIds() public {
        (Grant.Summary[] memory rows, uint256 next, uint256 total) = factory.listGrants(0, 1, Factory.Filter.All);
        assertEq(rows.length, 0);
        assertEq(next, 0);
        assertEq(total, 0);
        vm.expectRevert(Factory.InvalidPage.selector);
        factory.listGrants(0, 0, Factory.Filter.All);
        vm.expectRevert(Factory.InvalidPage.selector);
        factory.listGrants(0, 51, Factory.Filter.Active);
        vm.expectRevert(Factory.InvalidPage.selector);
        factory.listGrants(type(uint256).max, 1, Factory.Filter.All);
        vm.expectRevert(Factory.InvalidId.selector);
        factory.grantSummary(A);
    }

    function test_FullPageAndTailKeepCreationOrderAfterRecovery() public {
        stake(51 ether);
        for (uint256 i = 1; i <= 51; ++i) {
            create(bytes32(i), alice, 1 ether, START);
        }
        vm.prank(alice);
        factory.proposeBeneficiary(bytes32(uint256(1)), bob);
        vm.prank(bob);
        factory.acceptBeneficiary(bytes32(uint256(1)));
        (Grant.Summary[] memory rows, uint256 next, uint256 total) = factory.listGrants(0, 50, Factory.Filter.All);
        assertEq(rows.length, 50);
        assertEq(total, 51);
        assertEq(next, 50);
        assertEq(rows[0].beneficiary, bob);
        for (uint256 i; i < 50; ++i) {
            assertEq(rows[i].id, bytes32(i + 1));
        }
        (rows, next,) = factory.listGrants(next, 50, Factory.Filter.All);
        assertEq(rows.length, 1);
        assertEq(rows[0].id, bytes32(uint256(51)));
        assertEq(next, total);
    }
}
