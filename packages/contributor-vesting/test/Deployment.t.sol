// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {DeployContributorVesting as Deploy} from "../script/DeployContributorVesting.s.sol";
import {ContributorVestingFactory as Factory} from "../src/ContributorVestingFactory.sol";
import {Schedule} from "../src/VestingSchedule.sol";
import {IXMetro} from "../src/IXMetro.sol";
import {ScheduleFixtures} from "./ScheduleFixtures.sol";

contract DeploymentTest is Test, ScheduleFixtures {
    address private constant ETHEREUM_XMETRO = 0x68C41e98772c1526C9b7de3D9C181fB19c777777;
    address private constant ETHEREUM_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;

    Deploy internal script;

    function setUp() external {
        script = new Deploy();
    }

    function test_EthereumUsesTeamSafeAndCalendarSchedule() public {
        checkDeployment(
            1, 0x8F692D7abC6cDf567571276f76112Ec9A01DE309, ETHEREUM_XMETRO, ETHEREUM_USDC, ethereumSchedule()
        );
    }

    function test_BaseUsesStagingOwnerAndShortTimers() public {
        checkDeployment(
            8453,
            0x0D5b2b90dc75D4c084590a24385EB2bAe714Dc4a,
            0xd2929463Cf647ebFEBb8A1c4E8E1a501bB20D74c,
            0x4CE9c2d2e9655793C06cb1087c3aCED034c0f7Aa,
            baseSchedule()
        );
    }

    function checkDeployment(uint256 chainId, address admin, address xMetro, address usdc, Schedule memory rules)
        internal
    {
        vm.chainId(chainId);
        vm.etch(usdc, hex"00");
        vm.etch(xMetro, hex"00");
        vm.mockCall(xMetro, abi.encodeCall(IXMetro.rewardToken, ()), abi.encode(usdc));
        Factory factory = script.run(chainId);
        assertEq(factory.admin(), admin);
        assertEq(address(factory.xMetro()), xMetro);
        assertEq(address(factory.rewardToken()), usdc);
        assertEq(abi.encode(factory.schedule()), abi.encode(rules));
    }

    function test_RejectsUnsupportedChainAndMismatchedRPC() public {
        vm.chainId(1);
        vm.expectRevert(Deploy.WrongChain.selector);
        script.run(8453);
        vm.chainId(31337);
        vm.expectRevert(Deploy.UnsupportedChain.selector);
        script.run(31337);
    }

    function test_RejectsMissingCoreOrUnexpectedRewardToken() public {
        vm.chainId(1);
        vm.expectRevert(Deploy.UnexpectedToken.selector);
        script.run(1);
        vm.etch(ETHEREUM_XMETRO, hex"00");
        vm.expectRevert(Deploy.UnexpectedToken.selector);
        script.run(1);
        vm.etch(ETHEREUM_USDC, hex"00");
        vm.mockCall(ETHEREUM_XMETRO, abi.encodeCall(IXMetro.rewardToken, ()), abi.encode(address(this)));
        vm.expectRevert(Deploy.UnexpectedToken.selector);
        script.run(1);
    }
}
