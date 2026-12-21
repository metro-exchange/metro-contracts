// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {MetroToken} from "@metro/xmetro/src/metro.sol";
import {xMETRO as XMetroCore} from "@metro/xmetro/src/xMETRO.sol";
import {ERC20Mintable} from "@metro/xmetro/test/mocks/ERC20Mintable.sol";
import {MockXMetroDeFiAdapter} from "@metro/xmetro/test/mocks/MockXMetroDeFiAdapter.sol";
import {ContributorVestingFactory as Factory} from "../src/ContributorVestingFactory.sol";
import {ContributorVesting as Grant} from "../src/ContributorVesting.sol";
import {Schedule, TimeUnit} from "../src/VestingSchedule.sol";

abstract contract VestingTestBase is Test {
    uint64 internal constant START = 1_797_854_400;
    uint64 internal constant CLIFF = 1_813_579_200;
    uint64 internal constant END = 1_892_548_800;
    bytes32 internal constant A = "A";
    bytes32 internal constant B = "B";
    address internal safe = makeAddr("team Safe");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal operator = makeAddr("operator");

    MetroToken internal metro;
    ERC20Mintable internal usdc;
    XMetroCore internal core;
    Factory internal factory;

    function setUp() public virtual {
        vm.warp(START);
        usdc = new ERC20Mintable("USDC", "USDC", 6);
        metro = new MetroToken("METRO", "METRO", address(this));
        metro.setMinter(address(this), true);
        core = new XMetroCore(address(this), address(metro), address(usdc), safe, 20_000);
        core.setRewardDistributor(address(this));
        usdc.approve(address(core), type(uint256).max);
        factory = new Factory(safe, address(core), ethereum());
    }

    // xMETRO checks both bindings on its reward distributor.
    function xMETRO() external view returns (address) {
        return address(core);
    }

    function rewardToken() external view returns (address) {
        return address(usdc);
    }

    function ethereum() internal pure returns (Schedule memory) {
        return Schedule(TimeUnit.CalendarMonths, 6, 30, 1, 6);
    }

    function baseTimers() internal pure returns (Schedule memory) {
        return Schedule(TimeUnit.Seconds, 360, 720, 1, 6);
    }

    function stake(uint256 amount) internal {
        metro.mint(safe, amount);
        vm.startPrank(safe);
        metro.approve(address(core), amount);
        core.stake(amount);
        core.approve(address(factory), amount);
        vm.stopPrank();
    }

    function create(bytes32 id, address account, uint128 amount, uint64 start) internal returns (Grant) {
        vm.prank(safe);
        return Grant(factory.create(id, account, amount, start));
    }

    function fund(uint128 amount) internal returns (Grant) {
        stake(amount);
        return create(A, alice, amount, START);
    }

    function deposit(uint256 amount) internal {
        usdc.mint(address(this), amount);
        core.depositRewards(amount);
    }

    function configureAdapter() internal {
        MockXMetroDeFiAdapter adapter = new MockXMetroDeFiAdapter(address(core), address(usdc), address(metro), 1e12, 1);
        metro.mint(address(adapter), 1_000_000 ether);
        core.setDeFiAdapter(address(adapter));
        core.setAutoCompoundOperator(operator, true);
    }
}
