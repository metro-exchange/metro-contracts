// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IXMetroStaking {
    function METRO() external view returns (address);
    function stake(uint256 amount) external returns (uint256 mintedShares);
}
