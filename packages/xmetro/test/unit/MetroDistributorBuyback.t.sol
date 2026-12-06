// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Test.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {MetroDistributorBase} from "../../src/MetroDistributorBase.sol";
import {MetroDistributorV1} from "../../src/MetroDistributorV1.sol";
import {MetroDistributorV2} from "../../src/MetroDistributorV2.sol";
import {xMETRO} from "../../src/xMETRO.sol";
import {MetroDistributorFixture} from "../mocks/MetroDistributorFixture.sol";
import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";
import {MockOneInchExecutor, MockOneInchRouter} from "@metro/swap/test/mocks/MockOneInchRouter.sol";
import {MockUniswapV2Router} from "@metro/swap/test/mocks/MockUniswapV2Router.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";

abstract contract MetroDistributorBuybackTest is MetroDistributorFixture {
    uint256 internal constant GROSS = 1_000e6;
    uint256 internal constant DEADLINE_OFFSET = 300;

    xMETRO internal xmetro;
    MetroDistributorBase internal distributor;
    MockUniswapV2Router internal routerV2;
    MockOneInchRouter internal oneInch;
    address internal executor;

    address internal operator = makeAddr("operator");
    address internal outsider = makeAddr("outsider");
    address internal treasury = makeAddr("treasury");

    function _deployDistributor() internal virtual returns (MetroDistributorBase);
    function _recipient() internal view virtual returns (address);
    function _setRecipient(address recipient) internal virtual;
    function _expectedPending(uint256 gross) internal pure virtual returns (uint256);

    function setUp() public {
        _deployTokens();
        xmetro = _deployCoreWithStaker(100 ether);
        distributor = _deployDistributor();
        xmetro.setRewardDistributor(address(distributor));
        distributor.setOperator(operator, true);

        routerV2 = new MockUniswapV2Router();
        oneInch = new MockOneInchRouter();
        executor = address(new MockOneInchExecutor());
        distributor.setRouters(address(routerV2), address(oneInch));
        metro.mint(address(routerV2), 1_000_000 ether);
        metro.mint(address(oneInch), 1_000_000 ether);
    }

    function _distribute(uint256 amount) internal returns (uint256 pending) {
        usdc.mint(address(distributor), amount);
        vm.prank(operator);
        distributor.distribute(0);
        pending = distributor.pendingBuyback();
    }

    function _v2Data(uint256 maxIn) internal view returns (bytes memory) {
        return SwapData.v2(address(usdc), address(metro), maxIn);
    }

    function _desc(uint256 amount, uint256 minReturn) internal view returns (MockOneInchRouter.SwapDescription memory) {
        return MockOneInchRouter.SwapDescription({
            srcToken: IERC20(address(usdc)),
            dstToken: IERC20(address(metro)),
            srcReceiver: payable(executor),
            dstReceiver: payable(address(distributor)),
            amount: amount,
            minReturnAmount: minReturn,
            flags: 0
        });
    }

    function _oneInchData(MockOneInchRouter.SwapDescription memory desc) internal view returns (bytes memory) {
        return SwapData.oneInch(abi.encodeCall(MockOneInchRouter.swap, (executor, desc, hex"01")), desc.amount);
    }

    function _buyback(uint256 amountIn, uint256 minOut, bytes memory data) internal returns (uint256) {
        vm.prank(operator);
        return distributor.buyback(amountIn, minOut, block.timestamp + DEADLINE_OFFSET, data);
    }

    function _expectBuybackRevert(bytes memory reason, uint256 amountIn, uint256 minOut, bytes memory data) internal {
        uint256 pendingBefore = distributor.pendingBuyback();
        uint256 usdcBefore = usdc.balanceOf(address(distributor));
        vm.prank(operator);
        if (reason.length == 0) vm.expectRevert();
        else vm.expectRevert(reason);
        distributor.buyback(amountIn, minOut, block.timestamp + DEADLINE_OFFSET, data);
        assertEq(distributor.pendingBuyback(), pendingBefore);
        assertEq(usdc.balanceOf(address(distributor)), usdcBefore);
    }

    function _err(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodePacked(selector);
    }

    function test_DistributeSetsAsideBuybackShare() public {
        assertEq(_distribute(GROSS), _expectedPending(GROSS));
        assertEq(usdc.balanceOf(address(distributor)), _expectedPending(GROSS));
    }

    function test_V2RouteBuysAndDeliversMetro() public {
        uint256 pending = _distribute(GROSS);
        uint256 expectedOut = pending * 1e12;

        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.BuybackExecuted(_recipient(), pending, expectedOut, 0, 1e30);
        assertEq(_buyback(pending, expectedOut, _v2Data(pending)), expectedOut);

        assertEq(metro.balanceOf(_recipient()), expectedOut);
        assertEq(metro.balanceOf(address(distributor)), 0);
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.balanceOf(address(distributor)), 0);
        assertEq(usdc.allowance(address(distributor), address(routerV2)), 0);
    }

    function test_OneInchRouteBuysAndDeliversMetro() public {
        uint256 pending = _distribute(GROSS);

        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.BuybackExecuted(_recipient(), pending, pending, 0, 1e18);
        _buyback(pending, pending, _oneInchData(_desc(pending, pending)));

        assertEq(metro.balanceOf(_recipient()), pending);
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.allowance(address(distributor), address(oneInch)), 0);
    }

    function test_State_AmountChecks() public {
        bytes memory data = _v2Data(type(uint256).max);
        _expectBuybackRevert(_err(MetroDistributorBase.BuybackExceedsPending.selector), 1, 1, data);

        uint256 pending = _distribute(GROSS);
        _expectBuybackRevert(_err(MetroDistributorBase.ZeroAmount.selector), 0, 1, data);
        _expectBuybackRevert(_err(MetroDistributorBase.BuybackExceedsPending.selector), pending + 1, 1, data);
        _expectBuybackRevert(_err(SwapExecutor.InvalidSwapRequest.selector), pending, 0, data);

        vm.prank(operator);
        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        distributor.buyback(pending, 1, block.timestamp, data);
    }

    function test_State_SlippageAndAccountingFailuresKeepPending() public {
        uint256 pending = _distribute(GROSS);
        bytes memory data = _v2Data(pending);

        routerV2.setOutPerIn(1e11);
        _expectBuybackRevert(_err(SwapExecutor.SlippageExceeded.selector), pending, pending * 1e12, data);
        routerV2.setOutPerIn(1e12);

        routerV2.setMisreport(true);
        _expectBuybackRevert(_err(SwapExecutor.SwapAccountingMismatch.selector), pending, 1, data);
        routerV2.setMisreport(false);

        routerV2.setUnderspend(true);
        _expectBuybackRevert(_err(SwapExecutor.SwapAccountingMismatch.selector), pending, 1, data);
        routerV2.setUnderspend(false);

        oneInch.setMisreport(true);
        _expectBuybackRevert(
            _err(SwapExecutor.SwapAccountingMismatch.selector), pending, 1, _oneInchData(_desc(pending, 1))
        );
    }

    function test_State_UnusableRouteRevertsWhileDistributeKeepsAccruing() public {
        uint256 pending = _distribute(GROSS);
        bytes memory invalid = _err(SwapExecutor.InvalidSwapRequest.selector);

        _expectBuybackRevert(invalid, pending, 1, _v2Data(pending - 1));

        uint256 routerMetro = metro.balanceOf(address(routerV2));
        vm.prank(address(routerV2));
        metro.transfer(outsider, routerMetro);
        _expectBuybackRevert(bytes(""), pending, 1, _v2Data(pending));

        distributor.setRouters(address(0), address(0));
        bytes memory unset = _err(SwapExecutor.RouterNotSet.selector);
        _expectBuybackRevert(unset, pending, 1, _v2Data(pending));
        _expectBuybackRevert(unset, pending, 1, _oneInchData(_desc(pending, 1)));

        assertEq(_distribute(GROSS), pending + _expectedPending(GROSS));
    }

    function test_State_PartialBuybacksDrainPendingInChunks() public {
        uint256 pending = _distribute(GROSS);
        uint256 chunk = pending / 4;
        routerV2.setOutPerIn(1);
        _buyback(chunk, 1, _v2Data(chunk));
        assertEq(distributor.pendingBuyback(), pending - chunk);
        _buyback(pending - chunk, 1, _oneInchData(_desc(pending - chunk, 1)));
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.balanceOf(address(distributor)), 0);
    }

    function test_State_PendingAccumulatesAndIsNeverResplit() public {
        _distribute(GROSS);
        uint256 treasuryAfterFirst = usdc.balanceOf(treasury);
        uint256 pending = _distribute(GROSS);
        assertEq(pending, 2 * _expectedPending(GROSS));
        assertEq(usdc.balanceOf(treasury), 2 * treasuryAfterFirst);
        assertEq(usdc.balanceOf(address(distributor)), pending);

        vm.prank(operator);
        vm.expectRevert(MetroDistributorBase.ZeroAmount.selector);
        distributor.distribute(0);
    }

    function test_State_MaxAmountCapsOnlyTheUnreservedBalance() public {
        uint256 pending = _distribute(GROSS);
        usdc.mint(address(distributor), GROSS);
        vm.prank(operator);
        distributor.distribute(GROSS * 2);
        assertEq(distributor.pendingBuyback(), pending + _expectedPending(GROSS));
        assertEq(usdc.balanceOf(address(distributor)), distributor.pendingBuyback());
    }

    function test_State_RecipientIsReadAtBuybackTime() public {
        uint256 pending = _distribute(GROSS);
        address next = makeAddr("nextRecipient");
        _setRecipient(next);
        _buyback(pending, 1, _v2Data(pending));
        assertEq(metro.balanceOf(next), pending * 1e12);
    }

    function test_State_RescueClampsPendingToRemainingBalance() public {
        uint256 pending = _distribute(GROSS);
        distributor.rescueTokens(address(usdc), outsider, pending / 2);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);

        usdc.mint(address(distributor), 7e6);
        distributor.rescueTokens(address(usdc), outsider, 7e6);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);

        metro.mint(address(distributor), 1 ether);
        distributor.rescueTokens(address(metro), outsider, 1 ether);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);
    }

    function test_OnlyOperatorBuysBack() public {
        uint256 pending = _distribute(GROSS);
        vm.prank(outsider);
        vm.expectRevert(MetroDistributorBase.UnauthorizedOperator.selector);
        distributor.buyback(pending, 1, block.timestamp + 1, _v2Data(pending));
    }

    function test_SetRoutersRequiresOwnerAndCode() public {
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setRouters(address(0), address(0));

        vm.expectRevert(MetroDistributorBase.RouterNotContract.selector);
        distributor.setRouters(outsider, address(oneInch));
        vm.expectRevert(MetroDistributorBase.RouterNotContract.selector);
        distributor.setRouters(address(routerV2), outsider);

        vm.expectEmit(true, true, false, true, address(distributor));
        emit MetroDistributorBase.RoutersUpdated(address(0), address(oneInch));
        distributor.setRouters(address(0), address(oneInch));
        assertEq(distributor.routerV2(), address(0));
        assertEq(distributor.oneInchRouter(), address(oneInch));
    }

    function _buybackAt(uint256 outPerIn, uint256 amountIn) internal {
        routerV2.setOutPerIn(outPerIn);
        _buyback(amountIn, 1, _v2Data(amountIn));
    }

    function _expectPriceGuardRevert(uint256 outPerIn, uint256 amountIn) internal {
        routerV2.setOutPerIn(outPerIn);
        _expectBuybackRevert(
            _err(MetroDistributorBase.BuybackBelowReferencePrice.selector), amountIn, 1, _v2Data(amountIn)
        );
    }

    function test_PriceGuard_Defaults() public view {
        assertEq(distributor.maxPriceDeviationBps(), 2_000);
        assertEq(distributor.priceFollowTime(), 1 days);
        assertEq(distributor.referencePrice(), 0);
    }

    function test_PriceGuard_FirstBuybackSeedsReference() public {
        uint256 chunk = _distribute(GROSS) / 8;
        _buybackAt(1e11, chunk);
        assertEq(distributor.referencePrice(), 1e29);
        assertEq(distributor.referencePriceUpdatedAt(), block.timestamp);
    }

    function test_PriceGuard_ThresholdBoundary() public {
        uint256 chunk = _distribute(GROSS) / 8;
        _buybackAt(1e12, chunk);
        uint64 seededAt = distributor.referencePriceUpdatedAt();
        vm.warp(block.timestamp + 1 hours);

        _expectPriceGuardRevert(8e11 - 1, chunk);
        assertEq(distributor.referencePrice(), 1e30);
        assertEq(distributor.referencePriceUpdatedAt(), seededAt);

        _buybackAt(8e11, chunk);
        assertEq(distributor.referencePriceUpdatedAt(), block.timestamp);
        _distribute(GROSS);
    }

    function test_PriceGuard_BetterPriceAlwaysPassesAndMovesUp() public {
        uint256 chunk = _distribute(GROSS) / 8;
        _buybackAt(1e12, chunk);
        vm.warp(block.timestamp + 12 hours);
        _buybackAt(3e12, chunk);
        assertEq(distributor.referencePrice(), 2e30);
    }

    function test_PriceGuard_TimeWeightedMoveDown() public {
        uint256 chunk = _distribute(GROSS) / 8;
        _buybackAt(1e12, chunk);
        vm.warp(block.timestamp + 6 hours);
        _buybackAt(9e11, chunk);
        assertEq(distributor.referencePrice(), 0.975e30);

        _buybackAt(8e11, chunk);
        assertEq(distributor.referencePrice(), 0.975e30);

        vm.warp(block.timestamp + 2 days);
        _buybackAt(9e11, chunk);
        assertEq(distributor.referencePrice(), 0.9e30);
    }

    function test_PriceGuard_DustBuybacksCannotWalkReference() public {
        uint256 chunk = _distribute(GROSS) / 8;
        _buybackAt(1e12, chunk);
        for (uint256 i; i < 20; ++i) {
            _buybackAt(8e11, 1);
        }
        assertEq(distributor.referencePrice(), 1e30);

        for (uint256 i; i < 20; ++i) {
            vm.warp(block.timestamp + 1);
            _buybackAt(8e11, 1);
        }
        assertGe(distributor.referencePrice(), 1e30 - 20 * (uint256(0.2e30) / 1 days) - 20);
    }

    function test_PriceGuard_OwnerSetsReference() public {
        uint256 chunk = _distribute(GROSS) / 8;
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setReferencePrice(2e30);

        vm.expectEmit(false, false, false, true, address(distributor));
        emit MetroDistributorBase.ReferencePriceUpdated(0, 2e30);
        distributor.setReferencePrice(2e30);
        assertEq(distributor.referencePriceUpdatedAt(), block.timestamp);
        _expectPriceGuardRevert(1e12, chunk);

        distributor.setReferencePrice(0);
        _buybackAt(1e12, chunk);
        assertEq(distributor.referencePrice(), 1e30);
    }

    function test_PriceGuard_SetPriceGuardValidation() public {
        uint256 chunk = _distribute(GROSS) / 8;
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setPriceGuard(10_000, 1 days);

        vm.expectRevert(MetroDistributorBase.InvalidPriceGuard.selector);
        distributor.setPriceGuard(10_001, 1 days);
        vm.expectRevert(MetroDistributorBase.InvalidPriceGuard.selector);
        distributor.setPriceGuard(2_000, 0);

        vm.expectEmit(false, false, false, true, address(distributor));
        emit MetroDistributorBase.PriceGuardUpdated(10_000, 1 hours);
        distributor.setPriceGuard(10_000, 1 hours);
        assertEq(distributor.maxPriceDeviationBps(), 10_000);
        assertEq(distributor.priceFollowTime(), 1 hours);

        _buybackAt(1e12, chunk);
        _buybackAt(1, chunk);
    }

    function testFuzz_PriceGuard(uint256 refSeed, uint256 outSeed, uint32 elapsedSeed) public {
        uint256 chunk = _distribute(GROSS) / 8;
        uint256 ref = bound(refSeed, 1e24, 1e36);
        uint256 elapsed = bound(uint256(elapsedSeed), 0, 3 days);
        uint256 outPerIn = bound(outSeed, 1, 1e18);
        uint256 executed = outPerIn * 1e18;

        distributor.setReferencePrice(ref);
        vm.warp(block.timestamp + elapsed);
        metro.mint(address(routerV2), chunk * outPerIn);

        if (executed < ref * 8_000 / 10_000) {
            _expectPriceGuardRevert(outPerIn, chunk);
            assertEq(distributor.referencePrice(), ref);
            return;
        }

        _buybackAt(outPerIn, chunk);
        uint256 updated = distributor.referencePrice();
        assertGe(updated, Math.min(ref, executed));
        assertLe(updated, Math.max(ref, executed));
        if (elapsed >= 1 days) assertEq(updated, executed);
    }
}

contract MetroDistributorV1BuybackTest is MetroDistributorBuybackTest {
    address internal polVault = makeAddr("polVault");

    function _deployDistributor() internal override returns (MetroDistributorBase) {
        return new MetroDistributorV1(address(xmetro), treasury, polVault, address(this));
    }

    function _recipient() internal view override returns (address) {
        return MetroDistributorV1(address(distributor)).polVault();
    }

    function _setRecipient(address recipient) internal override {
        MetroDistributorV1(address(distributor)).setPolVault(recipient);
    }

    function _expectedPending(uint256 gross) internal pure override returns (uint256) {
        return gross / 10;
    }
}

contract MetroDistributorV2BuybackTest is MetroDistributorBuybackTest {
    function _deployDistributor() internal override returns (MetroDistributorBase) {
        return new MetroDistributorV2(address(xmetro), treasury, address(this));
    }

    function _recipient() internal view override returns (address) {
        return MetroDistributorV2(address(distributor)).burnAddress();
    }

    function _setRecipient(address recipient) internal override {
        MetroDistributorV2(address(distributor)).setBurnAddress(recipient);
    }

    function _expectedPending(uint256 gross) internal pure override returns (uint256) {
        return gross / 5;
    }
}
