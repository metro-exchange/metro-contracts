// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Test.sol";

import {MetroDistributorBase} from "../../src/MetroDistributorBase.sol";
import {MetroDistributorV2} from "../../src/MetroDistributorV2.sol";
import {xMETRO} from "../../src/xMETRO.sol";
import {MetroDistributorFixture} from "../mocks/MetroDistributorFixture.sol";
import {MockCommissionVault} from "../mocks/MockCommissionVault.sol";
import {MockUniswapV2Router} from "@metro/swap/test/mocks/MockUniswapV2Router.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";
import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";

contract MetroDistributorV2Test is MetroDistributorFixture {
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    xMETRO internal xmetro;
    MetroDistributorV2 internal distributor;

    address internal operator = makeAddr("operator");
    address internal outsider = makeAddr("outsider");
    address internal treasury = makeAddr("treasury");

    function setUp() public {
        _deployTokens();
        xmetro = _deployCoreWithStaker(100 ether);
        distributor = new MetroDistributorV2(address(xmetro), treasury, address(this));
        xmetro.setRewardDistributor(address(distributor));
        distributor.setOperator(operator, true);
    }

    function test_DefaultsAndMetroBinding() public {
        assertEq(address(distributor.metro()), address(metro));
        vm.expectEmit(false, false, false, true);
        emit MetroDistributorV2.BucketBpsUpdated(5_500, 2_500, 2_000);
        new MetroDistributorV2(address(xmetro), treasury, address(this));
        assertEq(distributor.stakersBps(), 5_500);
        assertEq(distributor.treasuryBps(), 2_500);
        assertEq(distributor.buybackBps(), 2_000);
        assertEq(distributor.treasury(), treasury);
    }

    function test_SetBucketBpsRequiresExactTotalAndOwner() public {
        vm.expectRevert(MetroDistributorV2.InvalidBucketBps.selector);
        distributor.setBucketBps(5_500, 2_500, 1_999);
        vm.expectRevert(MetroDistributorV2.InvalidBucketBps.selector);
        distributor.setBucketBps(5_500, 2_500, 2_001);

        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setBucketBps(7_500, 2_500, 0);

        vm.expectEmit(false, false, false, true, address(distributor));
        emit MetroDistributorV2.BucketBpsUpdated(7_500, 2_500, 0);
        distributor.setBucketBps(7_500, 2_500, 0);
        assertEq(distributor.stakersBps(), 7_500);
        assertEq(distributor.treasuryBps(), 2_500);
        assertEq(distributor.buybackBps(), 0);
    }

    function test_ProductionDistributeWorksWithBuybackDisabled() public {
        distributor.setBucketBps(7_500, 2_500, 0);
        usdc.mint(address(distributor), 100e6);
        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.Distributed(operator, 100e6, 0, 75e6, 25e6, 0, uint64(block.timestamp));
        vm.prank(operator);
        distributor.distribute(0);
        assertEq(usdc.balanceOf(address(xmetro)), 75e6);
        assertEq(usdc.balanceOf(treasury), 25e6);
    }

    function test_DefaultSplitSetsAsideBuybackBucket() public {
        MockCommissionVault vault = new MockCommissionVault(address(usdc), 100e6, address(distributor));
        distributor.setCommissionVault(address(vault));
        distributor.setMaxCommissionSplitBps(1_000);
        usdc.mint(address(distributor), 1_000e6);

        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.Distributed(operator, 1_000e6, 100e6, 495e6, 225e6, 180e6, uint64(block.timestamp));
        vm.prank(operator);
        distributor.distribute(0);

        assertEq(distributor.pendingBuyback(), 180e6);
        assertEq(usdc.balanceOf(address(distributor)), 180e6);
        assertEq(usdc.balanceOf(address(xmetro)), 495e6);
    }

    function test_BuybackDisabledKeepsExistingPendingBuyable() public {
        MockUniswapV2Router router = new MockUniswapV2Router();
        SwapExecutor swapper = new SwapExecutor(address(this), address(router), address(0));
        swapper.setCaller(address(distributor), true);
        distributor.setSwapExecutor(address(swapper));
        metro.mint(address(router), 1_000 ether);
        usdc.mint(address(distributor), 100e6);
        vm.prank(operator);
        distributor.distribute(0);

        distributor.setBucketBps(7_500, 2_500, 0);
        usdc.mint(address(distributor), 100e6);
        vm.prank(operator);
        distributor.distribute(0);
        assertEq(distributor.pendingBuyback(), 20e6);

        vm.prank(operator);
        distributor.buyback(20e6, 1, block.timestamp + 1, SwapData.v2(address(usdc), address(metro), 20e6));
        assertEq(metro.balanceOf(DEAD), 20 ether);
        assertEq(distributor.pendingBuyback(), 0);
    }

    function test_BurnAddressDefaultsToDeadAndOwnerCanChangeIt() public {
        assertEq(distributor.burnAddress(), DEAD);
        vm.expectRevert(MetroDistributorV2.ZeroBurnAddress.selector);
        distributor.setBurnAddress(address(0));
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setBurnAddress(outsider);

        address fund = makeAddr("assistanceFund");
        vm.expectEmit(true, true, false, true, address(distributor));
        emit MetroDistributorV2.BurnAddressUpdated(DEAD, fund);
        distributor.setBurnAddress(fund);
        assertEq(distributor.burnAddress(), fund);
    }
}
