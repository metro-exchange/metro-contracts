// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {SwapExecutor} from "../src/SwapExecutor.sol";
import {MockOneInchExecutor, MockOneInchRouter} from "./mocks/MockOneInchRouter.sol";
import {MockUniswapV2Router} from "./mocks/MockUniswapV2Router.sol";
import {SwapData} from "./SwapData.sol";

contract SwapExecutorHarness {
    function swap(SwapExecutor.Request memory request, address routerV2, address oneInchRouter, bytes calldata swapData)
        external
        returns (uint256)
    {
        return SwapExecutor.swapExactIn(request, routerV2, oneInchRouter, swapData);
    }
}

contract SwapExecutorTest is Test {
    uint256 internal constant AMOUNT = 100e6;

    ERC20Mock internal tokenIn;
    ERC20Mock internal tokenOut;
    SwapExecutorHarness internal harness;
    MockUniswapV2Router internal routerV2;
    MockOneInchRouter internal oneInch;
    address internal executor;
    address internal outsider = makeAddr("outsider");

    function setUp() public {
        tokenIn = new ERC20Mock();
        tokenOut = new ERC20Mock();
        harness = new SwapExecutorHarness();
        routerV2 = new MockUniswapV2Router();
        routerV2.setOutPerIn(2);
        oneInch = new MockOneInchRouter();
        executor = address(new MockOneInchExecutor());
        tokenIn.mint(address(harness), AMOUNT);
        tokenOut.mint(address(routerV2), 10 * AMOUNT);
        tokenOut.mint(address(oneInch), 10 * AMOUNT);
    }

    function _request(uint256 minOut) internal view returns (SwapExecutor.Request memory) {
        return SwapExecutor.Request({
            tokenIn: IERC20(address(tokenIn)),
            tokenOut: IERC20(address(tokenOut)),
            amountIn: AMOUNT,
            minAmountOut: minOut,
            deadline: block.timestamp + 300
        });
    }

    function _swap(SwapExecutor.Request memory request, bytes memory data) internal returns (uint256) {
        return harness.swap(request, address(routerV2), address(oneInch), data);
    }

    function _expectRevert(bytes4 reason, SwapExecutor.Request memory request, bytes memory data) internal {
        vm.expectRevert(reason);
        harness.swap(request, address(routerV2), address(oneInch), data);
    }

    function _expectInvalid(bytes memory data) internal {
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, _request(1), data);
    }

    function _v2Data() internal view returns (bytes memory) {
        return SwapData.v2(address(tokenIn), address(tokenOut), AMOUNT);
    }

    function _desc(uint256 minReturn) internal view returns (MockOneInchRouter.SwapDescription memory) {
        return MockOneInchRouter.SwapDescription({
            srcToken: IERC20(address(tokenIn)),
            dstToken: IERC20(address(tokenOut)),
            srcReceiver: payable(executor),
            dstReceiver: payable(address(harness)),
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

    function test_V2RouteSwapsAndClearsAllowance() public {
        assertEq(_swap(_request(2 * AMOUNT), _v2Data()), 2 * AMOUNT);
        assertEq(tokenOut.balanceOf(address(harness)), 2 * AMOUNT);
        assertEq(tokenIn.balanceOf(address(harness)), 0);
        assertEq(tokenIn.allowance(address(harness), address(routerV2)), 0);
    }

    function test_OneInchRouteSwapsAndClearsAllowance() public {
        assertEq(_swap(_request(AMOUNT), _oneInchData(_desc(AMOUNT))), AMOUNT);
        assertEq(tokenOut.balanceOf(address(harness)), AMOUNT);
        assertEq(tokenIn.balanceOf(address(harness)), 0);
        assertEq(tokenIn.allowance(address(harness), address(oneInch)), 0);
    }

    function test_OutputAlreadyHeldIsNotCounted() public {
        tokenOut.mint(address(harness), 7);
        assertEq(_swap(_request(1), _v2Data()), 2 * AMOUNT);
    }

    function test_EnvelopeChecks() public {
        address[] memory path = SwapData.path(address(tokenIn), address(tokenOut));
        _expectInvalid(abi.encode(keccak256("OTHER"), uint8(0), AMOUNT, abi.encode(path)));
        _expectInvalid(abi.encode(SwapData.DOMAIN, uint8(1), AMOUNT, abi.encode(path)));
        _expectInvalid(abi.encode(SwapData.DOMAIN, uint8(3), AMOUNT, abi.encode(path)));
        _expectInvalid(SwapData.v2(path, AMOUNT - 1));
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, _request(0), _v2Data());

        SwapExecutor.Request memory expired = _request(1);
        expired.deadline = block.timestamp;
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, expired, _v2Data());
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, expired, _oneInchData(_desc(1)));
    }

    function test_UnsetRouterReverts() public {
        vm.expectRevert(SwapExecutor.RouterNotSet.selector);
        harness.swap(_request(1), address(0), address(oneInch), _v2Data());
        vm.expectRevert(SwapExecutor.RouterNotSet.selector);
        harness.swap(_request(1), address(routerV2), address(0), _oneInchData(_desc(1)));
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
        _expectRevert(SwapExecutor.InvalidSwapRequest.selector, _request(2), _oneInchData(_desc(1)));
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
        _expectRevert(SwapExecutor.SlippageExceeded.selector, _request(2 * AMOUNT + 1), _v2Data());

        routerV2.setMisreport(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, _request(1), _v2Data());
        routerV2.setMisreport(false);

        routerV2.setUnderspend(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, _request(1), _v2Data());

        oneInch.setMisreport(true);
        _expectRevert(SwapExecutor.SwapAccountingMismatch.selector, _request(1), _oneInchData(_desc(1)));
    }
}
