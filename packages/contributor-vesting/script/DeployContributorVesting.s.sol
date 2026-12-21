// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {ContributorVestingFactory} from "../src/ContributorVestingFactory.sol";
import {IXMetro} from "../src/IXMetro.sol";
import {Schedule, TimeUnit} from "../src/VestingSchedule.sol";

/// @notice Deploy only the factory. The team Safe funds grants separately.
contract DeployContributorVesting is Script {
    struct Config {
        address admin;
        address xMetro;
        address rewardToken;
        Schedule rules;
    }

    error UnsupportedChain();
    error WrongChain();
    error UnexpectedToken();

    function configFor(uint256 chainId) public pure returns (Config memory) {
        if (chainId == 1) {
            return Config({
                admin: 0x8F692D7abC6cDf567571276f76112Ec9A01DE309,
                xMetro: 0x68C41e98772c1526C9b7de3D9C181fB19c777777,
                rewardToken: 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
                rules: Schedule(TimeUnit.CalendarMonths, 6, 30, 1, 6)
            });
        }
        if (chainId == 8453) {
            return Config({
                admin: 0x0D5b2b90dc75D4c084590a24385EB2bAe714Dc4a,
                xMetro: 0xd2929463Cf647ebFEBb8A1c4E8E1a501bB20D74c,
                rewardToken: 0x4CE9c2d2e9655793C06cb1087c3aCED034c0f7Aa,
                rules: Schedule(TimeUnit.Seconds, 360, 720, 1, 6)
            });
        }
        revert UnsupportedChain();
    }

    /// @dev The explicit chain ID must agree with the connected network.
    function run(uint256 expectedChainId) external returns (ContributorVestingFactory factory) {
        if (block.chainid != expectedChainId) revert WrongChain();
        Config memory config = configFor(expectedChainId);
        if (
            config.xMetro.code.length == 0 || config.rewardToken.code.length == 0
                || address(IXMetro(config.xMetro).rewardToken()) != config.rewardToken
        ) revert UnexpectedToken();

        vm.startBroadcast();
        factory = new ContributorVestingFactory(config.admin, config.xMetro, config.rules);
        vm.stopBroadcast();
    }
}
