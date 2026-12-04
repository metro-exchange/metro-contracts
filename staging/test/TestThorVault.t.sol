// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TestTHOR} from "../contracts/TestTHOR.sol";
import {TestThorVault} from "../contracts/TestThorVault.sol";
import {TestUSDC} from "../contracts/TestUSDC.sol";
import {TestUTHOR} from "../contracts/TestUTHOR.sol";
import {TestVTHOR} from "../contracts/TestVTHOR.sol";

contract TestThorVaultTest is Test {
    TestTHOR thor;
    TestUSDC usdc;
    TestUTHOR uThor;
    TestVTHOR vThor;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address payer = address(0xFEE);

    function setUp() public {
        thor = new TestTHOR();
        usdc = new TestUSDC();
        uThor = new TestUTHOR(IERC20(address(thor)), IERC20(address(usdc)));
        vThor = new TestVTHOR(IERC20(address(thor)));
        thor.mint(alice, 1000e18);
        thor.mint(bob, 1000e18);
        usdc.mint(address(this), 1000e6);
        usdc.approve(address(uThor), type(uint256).max);
    }

    function _deposit(TestThorVault vault, address user, uint256 amount) private {
        vm.startPrank(user);
        thor.approve(address(vault), amount);
        vault.deposit(amount, user);
        vm.stopPrank();
    }

    function test_redeemReturnsThor() public {
        _deposit(vThor, alice, 100e18);
        uint256 shares = vThor.balanceOf(alice);
        vm.prank(alice);
        vThor.redeem(shares, alice, alice);
        assertEq(thor.balanceOf(alice), 1000e18);
        assertEq(vThor.balanceOf(alice), 0);
    }

    function test_rewardsSplitProRataAndSurviveRedeem() public {
        _deposit(uThor, alice, 300e18);
        _deposit(uThor, bob, 100e18);
        uThor.addRewards(40e6);
        assertEq(uThor.claimable(alice), 30e6);
        assertEq(uThor.claimable(bob), 10e6);

        uint256 shares = uThor.balanceOf(alice);
        vm.prank(alice);
        uThor.redeem(shares, alice, alice);
        assertEq(uThor.claimable(alice), 30e6);

        vm.prank(alice);
        uThor.claimRewards();
        assertEq(usdc.balanceOf(alice), 30e6);
        assertEq(uThor.claimable(alice), 0);
    }

    function test_anyonePaysRewardsFromTheirOwnBalance() public {
        _deposit(uThor, alice, 100e18);
        usdc.mint(payer, 25e6);
        vm.startPrank(payer);
        usdc.approve(address(uThor), 25e6);
        uThor.addRewards(25e6);
        vm.stopPrank();
        assertEq(usdc.balanceOf(payer), 0);
        assertEq(uThor.claimable(alice), 25e6);
    }

    function test_rewardsNeedThePayersAllowance() public {
        _deposit(uThor, alice, 100e18);
        usdc.mint(payer, 25e6);
        vm.prank(payer);
        vm.expectRevert();
        uThor.addRewards(25e6);
    }

    function test_lateDepositorEarnsNothingFromEarlierRewards() public {
        _deposit(uThor, alice, 100e18);
        uThor.addRewards(10e6);
        _deposit(uThor, bob, 100e18);
        assertEq(uThor.claimable(bob), 0);
        vm.prank(bob);
        vm.expectRevert("Nothing to claim");
        uThor.claimRewards();
    }

    function test_rewardsNeedHolders() public {
        vm.expectRevert("No shares");
        uThor.addRewards(1);
    }

    function test_vaultWithoutRewardTokenRejectsRewards() public {
        _deposit(vThor, alice, 100e18);
        vm.expectRevert("No rewards");
        vThor.addRewards(1);
    }
}
