// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface IUniswapV2Router02 {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}

interface IOneInchAggregationRouterV6 {
    struct SwapDescription {
        IERC20 srcToken;
        IERC20 dstToken;
        address payable srcReceiver;
        address payable dstReceiver;
        uint256 amount;
        uint256 minReturnAmount;
        uint256 flags;
    }

    function swap(address executor, SwapDescription calldata desc, bytes calldata data)
        external
        payable
        returns (uint256 returnAmount, uint256 spentAmount);
}

library SwapExecutor {
    using SafeERC20 for IERC20;

    error InvalidSwapRequest();
    error RouterNotSet();
    error SwapAccountingMismatch();
    error SlippageExceeded();

    struct Request {
        IERC20 tokenIn;
        IERC20 tokenOut;
        uint256 amountIn;
        uint256 minAmountOut;
        uint256 deadline;
    }

    uint8 private constant DEX_V2 = 0;
    uint8 private constant DEX_ONEINCH = 2;
    bytes32 private constant SWAP_DATA_DOMAIN = keccak256("XMETRO_SWAP_V2");
    uint256 private constant ONEINCH_FORBIDDEN_FLAGS = 7;

    modifier withAllowance(IERC20 token, address router, uint256 amount) {
        if (router == address(0)) revert RouterNotSet();
        token.forceApprove(router, amount);
        _;
        token.forceApprove(router, 0);
    }

    function swapExactIn(Request memory request, address routerV2, address oneInchRouter, bytes calldata swapData)
        internal
        returns (uint256 amountOut)
    {
        (bytes32 domain, uint8 dexType, uint256 maxIn, bytes memory routeData) =
            abi.decode(swapData, (bytes32, uint8, uint256, bytes));
        if (
            domain != SWAP_DATA_DOMAIN || request.amountIn > maxIn || request.minAmountOut == 0
                || request.deadline <= block.timestamp
        ) revert InvalidSwapRequest();

        uint256 inBefore = request.tokenIn.balanceOf(address(this));
        uint256 outBefore = request.tokenOut.balanceOf(address(this));
        uint256 reported;
        if (dexType == DEX_V2) reported = _swapV2(request, routerV2, routeData);
        else if (dexType == DEX_ONEINCH) reported = _swapOneInch(request, oneInchRouter, routeData);
        else revert InvalidSwapRequest();

        amountOut = request.tokenOut.balanceOf(address(this)) - outBefore;
        if (inBefore - request.tokenIn.balanceOf(address(this)) != request.amountIn || reported != amountOut) {
            revert SwapAccountingMismatch();
        }
        if (amountOut < request.minAmountOut) revert SlippageExceeded();
    }

    function _swapV2(Request memory request, address router, bytes memory routeData)
        private
        withAllowance(request.tokenIn, router, request.amountIn)
        returns (uint256)
    {
        address[] memory path = abi.decode(routeData, (address[]));
        if (
            path.length < 2 || path[0] != address(request.tokenIn) || path[path.length - 1] != address(request.tokenOut)
        ) revert InvalidSwapRequest();
        uint256[] memory amounts = IUniswapV2Router02(router)
            .swapExactTokensForTokens(request.amountIn, request.minAmountOut, path, address(this), request.deadline);
        return amounts[amounts.length - 1];
    }

    function _swapOneInch(Request memory request, address router, bytes memory routeData)
        private
        withAllowance(request.tokenIn, router, request.amountIn)
        returns (uint256 returnAmount)
    {
        if (bytes4(routeData) != IOneInchAggregationRouterV6.swap.selector) revert InvalidSwapRequest();
        (address executor, IOneInchAggregationRouterV6.SwapDescription memory desc, bytes memory executorData) =
            abi.decode(_withoutSelector(routeData), (address, IOneInchAggregationRouterV6.SwapDescription, bytes));
        if (
            executor.code.length == 0 || desc.srcReceiver.code.length == 0 || executorData.length == 0
                || desc.srcToken != request.tokenIn || desc.dstToken != request.tokenOut
                || desc.dstReceiver != address(this) || desc.amount != request.amountIn
                || desc.minReturnAmount < request.minAmountOut || desc.flags & ONEINCH_FORBIDDEN_FLAGS != 0
        ) revert InvalidSwapRequest();
        (returnAmount,) = IOneInchAggregationRouterV6(router).swap(executor, desc, executorData);
    }

    function _withoutSelector(bytes memory data) private pure returns (bytes memory args) {
        args = new bytes(data.length - 4);
        assembly ("memory-safe") {
            mcopy(add(args, 32), add(data, 36), mload(args))
        }
    }
}
