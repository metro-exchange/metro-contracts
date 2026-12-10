// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SwapExecutor} from "../src/SwapExecutor.sol";
import {MockOneInchExecutor, MockOneInchRouter} from "./mocks/MockOneInchRouter.sol";
import {MockUniswapV2Router} from "./mocks/MockUniswapV2Router.sol";
import {SwapData} from "./SwapData.sol";

contract SwapExecutorTest is Test {
    uint256 internal constant AMOUNT = 100e6;

    ERC20Mock internal tokenIn;
    ERC20Mock internal tokenOut;
    SwapExecutor internal swapper;
    MockUniswapV2Router internal routerV2;
    MockOneInchRouter internal oneInch;
    address internal executor;
    address internal outsider = makeAddr("outsider");

    function setUp() public {
        tokenIn = new ERC20Mock();
        tokenOut = new ERC20Mock();
        routerV2 = new MockUniswapV2Router();
        routerV2.setOutPerIn(2);
        oneInch = new MockOneInchRouter();
        executor = address(new MockOneInchExecutor());
        swapper = new SwapExecutor(address(this), address(routerV2), address(oneInch));
        swapper.setCaller(address(this), true);
        tokenIn.mint(address(this), AMOUNT);
        tokenIn.approve(address(swapper), AMOUNT);
        tokenOut.mint(address(routerV2), 10 * AMOUNT);
        tokenOut.mint(address(oneInch), 10 * AMOUNT);
    }

    function _swap(uint256 minOut, uint256 deadline, bytes memory data) internal returns (uint256) {
        return swapper.swap(IERC20(address(tokenIn)), IERC20(address(tokenOut)), AMOUNT, minOut, deadline, data);
    }

    function _swap(uint256 minOut, bytes memory data) internal returns (uint256) {
        return _swap(minOut, block.timestamp + 300, data);
    }

    function _expectRevert(bytes4 reason, uint256 minOut, bytes memory data) internal {
        vm.expectRevert(reason);
        _swap(minOut, data);
    }

    function _expectInvalid(bytes memory data) internal {
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, 1, data);
    }

    function _v2Data() internal view returns (bytes memory) {
        return SwapData.v2(address(tokenIn), address(tokenOut), AMOUNT);
    }

    function _desc(uint256 minReturn) internal view returns (MockOneInchRouter.SwapDescription memory) {
        return MockOneInchRouter.SwapDescription({
            srcToken: IERC20(address(tokenIn)),
            dstToken: IERC20(address(tokenOut)),
            srcReceiver: payable(executor),
            dstReceiver: payable(address(swapper)),
            amount: AMOUNT,
            minReturnAmount: minReturn,
            flags: 0
        });
    }

    function _swapCall(address executor_, MockOneInchRouter.SwapDescription memory desc, bytes memory data)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(MockOneInchRouter.swap, (executor_, desc, data));
    }

    function _oneInchData(MockOneInchRouter.SwapDescription memory desc) internal view returns (bytes memory) {
        return SwapData.oneInch(_swapCall(executor, desc, hex"01"), AMOUNT);
    }

    function _assertSwapped(address router, uint256 amountOut) internal view {
        assertEq(tokenOut.balanceOf(address(this)), amountOut);
        assertEq(tokenIn.balanceOf(address(this)), 0);
        assertEq(tokenIn.balanceOf(address(swapper)), 0);
        assertEq(tokenOut.balanceOf(address(swapper)), 0);
        assertEq(tokenIn.allowance(address(swapper), router), 0);
        assertEq(tokenIn.allowance(address(this), address(swapper)), 0);
    }

    function test_V2RouteSwapsAndReturnsOutputToCaller() public {
        vm.expectEmit(address(swapper));
        emit SwapExecutor.Swapped(
            address(this), IERC20(address(tokenIn)), IERC20(address(tokenOut)), AMOUNT, 2 * AMOUNT
        );
        assertEq(_swap(2 * AMOUNT, _v2Data()), 2 * AMOUNT);
        _assertSwapped(address(routerV2), 2 * AMOUNT);
    }

    function test_OneInchRouteSwapsAndReturnsOutputToCaller() public {
        assertEq(_swap(AMOUNT, _oneInchData(_desc(AMOUNT))), AMOUNT);
        _assertSwapped(address(oneInch), AMOUNT);
    }

    function test_OutputAlreadyHeldIsNotCounted() public {
        tokenOut.mint(address(swapper), 7);
        assertEq(_swap(1, _v2Data()), 2 * AMOUNT);
        assertEq(tokenOut.balanceOf(address(swapper)), 7);
    }

    function test_OnlyWhitelistedCallersSwap() public {
        tokenIn.mint(outsider, AMOUNT);
        vm.startPrank(outsider);
        tokenIn.approve(address(swapper), AMOUNT);
        vm.expectRevert(SwapExecutor.UnauthorizedCaller.selector);
        _swap(1, _v2Data());
        vm.stopPrank();

        vm.expectEmit(address(swapper));
        emit SwapExecutor.CallerUpdated(address(this), false);
        swapper.setCaller(address(this), false);
        _expectRevert(SwapExecutor.UnauthorizedCaller.selector, 1, _v2Data());

        vm.expectRevert(SwapExecutor.InvalidCaller.selector);
        swapper.setCaller(address(0), true);
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        swapper.setCaller(outsider, true);
    }

    function test_SetRoutersRequiresOwnerAndCode() public {
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        swapper.setRouters(address(0), address(0));

        vm.expectRevert(SwapExecutor.RouterNotContract.selector);
        swapper.setRouters(outsider, address(oneInch));
        vm.expectRevert(SwapExecutor.RouterNotContract.selector);
        swapper.setRouters(address(routerV2), outsider);
        vm.expectRevert(SwapExecutor.RouterNotContract.selector);
        new SwapExecutor(address(this), outsider, address(0));

        vm.expectEmit(address(swapper));
        emit SwapExecutor.RoutersUpdated(address(0), address(oneInch));
        swapper.setRouters(address(0), address(oneInch));
        assertEq(swapper.routerV2(), address(0));
        assertEq(swapper.oneInchRouter(), address(oneInch));
    }

    function test_EnvelopeChecks() public {
        address[] memory path = SwapData.path(address(tokenIn), address(tokenOut));
        _expectInvalid(abi.encode(keccak256("OTHER"), uint8(0), AMOUNT, abi.encode(path)));
        _expectInvalid(abi.encode(SwapData.DOMAIN, uint8(1), AMOUNT, abi.encode(path)));
        _expectInvalid(abi.encode(SwapData.DOMAIN, uint8(3), AMOUNT, abi.encode(path)));
        _expectInvalid(SwapData.v2(path, AMOUNT - 1));
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, 0, _v2Data());

        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        swapper.swap(IERC20(address(tokenIn)), IERC20(address(tokenOut)), 0, 1, block.timestamp + 300, _v2Data());
        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        _swap(1, block.timestamp, _v2Data());
        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        _swap(1, block.timestamp, _oneInchData(_desc(1)));
    }

    function test_UnsetRouterReverts() public {
        swapper.setRouters(address(0), address(0));
        _expectRevert(SwapExecutor.RouterNotSet.selector, 1, _v2Data());
        _expectRevert(SwapExecutor.RouterNotSet.selector, 1, _oneInchData(_desc(1)));
    }

    function test_V2PathChecks() public {
        _expectInvalid(SwapData.v2(address(tokenOut), address(tokenOut), AMOUNT));
        _expectInvalid(SwapData.v2(address(tokenIn), address(tokenIn), AMOUNT));
        _expectInvalid(SwapData.v2(new address[](1), AMOUNT));
        _expectInvalid(SwapData.v2(new address[](0), AMOUNT));
    }

    function test_OneInchCalldataChecks() public {
        MockOneInchRouter.SwapDescription memory desc;

        _expectInvalid(SwapData.oneInch(_swapCall(outsider, _desc(1), hex"01"), AMOUNT));
        _expectInvalid(SwapData.oneInch(_swapCall(executor, _desc(1), ""), AMOUNT));

        desc = _desc(1);
        desc.srcReceiver = payable(outsider);
        _expectInvalid(_oneInchData(desc));
        desc = _desc(1);
        desc.srcToken = IERC20(address(tokenOut));
        _expectInvalid(_oneInchData(desc));
        desc = _desc(1);
        desc.dstToken = IERC20(address(tokenIn));
        _expectInvalid(_oneInchData(desc));
        desc = _desc(1);
        desc.dstReceiver = payable(outsider);
        _expectInvalid(_oneInchData(desc));
        desc = _desc(1);
        desc.amount = AMOUNT - 1;
        _expectInvalid(_oneInchData(desc));
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, 2, _oneInchData(_desc(1)));
        for (uint256 flag = 1; flag <= 4; flag <<= 1) {
            desc = _desc(1);
            desc.flags = flag;
            _expectInvalid(_oneInchData(desc));
        }

        bytes memory wrongSelector = _swapCall(executor, _desc(1), hex"01");
        wrongSelector[0] = 0x00;
        _expectInvalid(SwapData.oneInch(wrongSelector, AMOUNT));
        _expectInvalid(SwapData.oneInch(hex"07ed23", AMOUNT));
    }

    function test_SlippageAndAccountingFailures() public {
        _expectRevert(SwapExecutor.SlippageExceeded.selector, 2 * AMOUNT + 1, _v2Data());

        routerV2.setMisreport(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, 1, _v2Data());
        routerV2.setMisreport(false);

        routerV2.setUnderspend(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, 1, _v2Data());

        oneInch.setMisreport(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, 1, _oneInchData(_desc(1)));
    }
}
