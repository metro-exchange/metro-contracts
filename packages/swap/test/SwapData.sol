// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockOneInchRouter} from "./mocks/MockOneInchRouter.sol";

library SwapData {
    bytes32 internal constant DOMAIN = keccak256("XMETRO_SWAP_V2");

    function v2(address[] memory path) internal pure returns (bytes memory) {
        return abi.encode(DOMAIN, uint8(0), uint256(0), abi.encode(path));
    }

    function v2(address tokenIn, address tokenOut) internal pure returns (bytes memory) {
        address[] memory path = new address[](2);
        path[0] = tokenIn;
        path[1] = tokenOut;
        return v2(path);
    }

    function oneInch(bytes memory swapCall) internal pure returns (bytes memory) {
        return abi.encode(DOMAIN, uint8(2), uint256(0), swapCall);
    }

    function oneInch(address executor, MockOneInchRouter.SwapDescription memory desc, bytes memory executorData)
        internal
        pure
        returns (bytes memory)
    {
        return oneInch(abi.encodeCall(MockOneInchRouter.swap, (executor, desc, executorData)));
    }

    function description(
        address tokenIn,
        address tokenOut,
        address srcReceiver,
        address dstReceiver,
        uint256 amount,
        uint256 minReturn
    ) internal pure returns (MockOneInchRouter.SwapDescription memory) {
        return MockOneInchRouter.SwapDescription({
            srcToken: IERC20(tokenIn),
            dstToken: IERC20(tokenOut),
            srcReceiver: payable(srcReceiver),
            dstReceiver: payable(dstReceiver),
            amount: amount,
            minReturnAmount: minReturn,
            flags: 0
        });
    }
}
