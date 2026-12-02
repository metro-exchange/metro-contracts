// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

library SwapData {
    bytes32 internal constant DOMAIN = keccak256("XMETRO_SWAP_V2");

    function v2(address[] memory path, uint256 maxIn) internal pure returns (bytes memory) {
        return abi.encode(DOMAIN, uint8(0), maxIn, abi.encode(path));
    }

    function v2(address tokenIn, address tokenOut, uint256 maxIn) internal pure returns (bytes memory) {
        return v2(path(tokenIn, tokenOut), maxIn);
    }

    function oneInch(bytes memory swapCall, uint256 maxIn) internal pure returns (bytes memory) {
        return abi.encode(DOMAIN, uint8(2), maxIn, swapCall);
    }

    function path(address tokenIn, address tokenOut) internal pure returns (address[] memory hops) {
        hops = new address[](2);
        hops[0] = tokenIn;
        hops[1] = tokenOut;
    }
}
