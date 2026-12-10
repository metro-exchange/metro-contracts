// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TestThorVault} from "./TestThorVault.sol";

/// @notice Staging copy of THORSwap's yTHOR, migrated to METRO: THOR staked for USDC rewards, which anyone adds with addRewards.
contract TestYTHOR is TestThorVault {
    constructor(IERC20 thor, IERC20 usdc) TestThorVault(thor, usdc, "YieldTHOR", "yTHOR") {}
}
