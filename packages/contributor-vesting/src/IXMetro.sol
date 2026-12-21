// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @dev The vesting contracts only handle ordinary xMETRO shares.
interface IXMetro is IERC20 {
    function rewardToken() external view returns (IERC20);

    function paused() external view returns (bool);
    function claimRewards() external returns (uint256);
    function claimable(address account) external view returns (uint256);
    function autocompoundEnabled(address account) external view returns (bool);
    function enableAutocompound() external;
    function disableAutocompound() external;
    function autocompound(uint256 minMetroOut, uint256 deadline, bytes calldata swapData) external returns (uint256);
}
