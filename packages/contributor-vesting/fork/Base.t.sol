// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {xMETRO as XMetroCore} from "@metro/xmetro/src/xMETRO.sol";
import {XMetroDeFiAdapter} from "@metro/xmetro/src/XMetroDeFiAdapter.sol";
import {DeployContributorVesting as Deploy} from "../script/DeployContributorVesting.s.sol";
import {ContributorVestingFactory as Factory} from "../src/ContributorVestingFactory.sol";
import {ContributorVesting as Grant} from "../src/ContributorVesting.sol";

interface IStagingRouter {
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
}

contract BaseVestingForkTest is Test {
    address internal constant OPERATOR = 0x19b293d784331f33a8043724862E6c78CE5800ce;
    IStagingRouter internal constant ROUTER = IStagingRouter(0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24);
    bytes32 internal constant ID = "rehearsal";
    address internal alice = makeAddr("contributor");
    address internal bob = makeAddr("replacement wallet");
    address internal admin;
    Factory internal factory;
    Grant internal grant;
    XMetroCore internal core;
    IERC20 internal usdc;
    uint64 internal start;

    function setUp() external {
        vm.createSelectFork(vm.envString("BASE_RPC_URL"), vm.envOr("VESTING_BASE_BLOCK", uint256(73_414_072)));
        emit log_named_uint("Base block", block.number);
        factory = new Deploy().run(8453);
        admin = factory.admin();
        core = XMetroCore(address(factory.xMetro()));
        usdc = factory.rewardToken();
        start = uint64(block.timestamp);
        IERC20 metro = IERC20(address(core.METRO()));
        vm.startPrank(admin);
        metro.approve(address(core), 3600 ether);
        core.stake(3600 ether);
        core.approve(address(factory), 3600 ether);
        grant = Grant(factory.create(ID, alice, 3600 ether, start));
        vm.stopPrank();
    }

    /// @dev Fund a controlled local reward deposit through the existing distributor.
    function deposit() internal returns (uint256 pending) {
        address distributor = core.rewardDistributor();
        vm.prank(admin);
        assertTrue(usdc.transfer(distributor, 2e6));
        vm.startPrank(distributor);
        usdc.approve(address(core), 2e6);
        core.depositRewards(2e6);
        vm.stopPrank();
        pending = core.claimable(address(grant));
        assertGt(pending, 0);
    }

    function swapQuote(uint256 pending) internal view returns (uint256 quote, bytes memory route) {
        address[] memory path = new address[](2);
        path[0] = address(usdc);
        path[1] = address(core.METRO());
        quote = ROUTER.getAmountsOut(pending, path)[1];
        assertGt(quote, 0);
        route = abi.encode(keccak256("XMETRO_SWAP_V2"), uint8(0), pending, abi.encode(path));
    }

    function test_OneOffSwapChecksDeadlineAndKeepsOperatorOptOut() public {
        uint256 pending = deposit();
        (uint256 quote, bytes memory route) = swapQuote(pending);
        vm.startPrank(alice);
        vm.expectRevert(XMetroDeFiAdapter.InvalidExecutionRequest.selector);
        grant.autocompound(quote, start, route);
        assertEq(core.claimable(address(grant)), pending);
        assertEq(grant.autocompound(quote, start + 60, route), quote);
        assertFalse(grant.autocompoundEnabled());
        assertEq(grant.claimRewards(), 0);
        assertEq(grant.release(), quote);
        vm.stopPrank();
        assertEq(core.balanceOf(alice), quote);
        assertEq(core.balanceOf(address(grant)), 3600 ether);
    }

    function compound(uint256 pending) internal returns (uint256 minted) {
        (uint256 quote, bytes memory route) = swapQuote(pending);
        address[] memory accounts = new address[](1);
        accounts[0] = address(grant);
        vm.prank(OPERATOR);
        minted = core.autocompoundBatch(accounts, quote, start + 60, route);
        assertEq(minted, quote);
    }

    function test_StagingRewardsOperatorSwapAndAllThreeReleaseTimes() public {
        uint256 initial = deposit();
        vm.startPrank(alice);
        assertEq(grant.claimRewards(), initial);
        grant.enableAutocompound();
        vm.stopPrank();
        uint256 extra = compound(deposit());
        vm.startPrank(alice);
        assertEq(grant.release(), extra);
        grant.disableAutocompound();
        vm.stopPrank();
        assertFalse(grant.autocompoundEnabled());

        uint256 afterOptOut = deposit();
        vm.startPrank(alice);
        assertEq(grant.claimRewards(), afterOptOut);
        assertEq(usdc.balanceOf(alice), initial + afterOptOut);
        vm.warp(start + 359);
        assertEq(grant.release(), 0);
        vm.warp(start + 360);
        assertEq(grant.release(), 600 ether);
        vm.warp(start + 720);
        assertEq(grant.release(), 1500 ether);
        vm.warp(start + 1080);
        assertEq(grant.release(), 1500 ether);
        vm.stopPrank();
        assertEq(core.balanceOf(alice), 3600 ether + extra);
        assertEq(core.balanceOf(address(grant)), 0);
    }

    function test_ContributorKeepsVestedSharesAndRewardsAfterMinuteTwelveRevocation() public {
        uint256 pending = deposit();
        uint256 before = core.balanceOf(admin);
        vm.warp(start + 720);
        vm.startPrank(admin);
        assertEq(factory.revoke(ID), 1500 ether);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        grant.release();
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        grant.claimRewards();
        vm.stopPrank();
        assertEq(core.balanceOf(admin), before + 1500 ether);
        vm.warp(start + 1080);
        vm.startPrank(alice);
        assertEq(grant.release(), 2100 ether);
        assertEq(grant.claimRewards(), pending);
        vm.stopPrank();
        assertEq(core.balanceOf(alice), 2100 ether);
        assertEq(usdc.balanceOf(alice), pending);
    }

    function test_AdminCanRecoverWalletAfterRevocationWithoutWithdrawingVestedShares() public {
        uint256 pending = deposit();
        uint256 before = core.balanceOf(admin);
        vm.warp(start + 720);
        vm.startPrank(admin);
        assertEq(factory.revoke(ID), 1500 ether);
        factory.proposeBeneficiary(ID, bob);
        vm.stopPrank();
        vm.prank(bob);
        factory.acceptBeneficiary(ID);
        assertEq(core.balanceOf(address(grant)), 2100 ether);
        vm.prank(alice);
        vm.expectRevert(Grant.OnlyBeneficiary.selector);
        grant.release();
        vm.startPrank(bob);
        assertEq(grant.release(), 2100 ether);
        assertEq(grant.claimRewards(), pending);
        grant.enableAutocompound();
        assertTrue(grant.autocompoundEnabled());
        vm.stopPrank();
        assertEq(core.balanceOf(admin), before + 1500 ether);
        assertEq(core.balanceOf(bob), 2100 ether);
        assertEq(usdc.balanceOf(bob), pending);
    }
}
