// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract MockUniswapV2Router {
    uint256 public outPerIn = 1e12;
    bool private misreport;
    bool private underspend;

    function setOutPerIn(uint256 value) external {
        outPerIn = value;
    }

    function setMisreport(bool value) external {
        misreport = value;
    }

    function setUnderspend(bool value) external {
        underspend = value;
    }

    function swapExactTokensForTokens(uint256 amountIn, uint256, address[] calldata path, address to, uint256)
        external
        returns (uint256[] memory amounts)
    {
        uint256 spent = underspend ? amountIn - 1 : amountIn;
        uint256 out = spent * outPerIn;
        require(IERC20(path[0]).transferFrom(msg.sender, address(this), spent), "MockV2: pull failed");
        require(IERC20(path[path.length - 1]).transfer(to, out), "MockV2: output failed");
        amounts = new uint256[](path.length);
        amounts[0] = spent;
        amounts[path.length - 1] = misreport ? out + 1 : out;
    }
}
