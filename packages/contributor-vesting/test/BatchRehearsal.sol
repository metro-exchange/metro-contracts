// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {xMETRO as XMetroCore} from "@metro/xmetro/src/xMETRO.sol";
import {ContributorVestingFactory as Factory} from "../src/ContributorVestingFactory.sol";
import {ContributorVesting as Grant} from "../src/ContributorVesting.sol";
import {ScheduleFixtures} from "./ScheduleFixtures.sol";

abstract contract BatchRehearsal is Test, ScheduleFixtures {
    uint256 internal constant TOTAL = 5_000_000 ether;

    function syntheticGrants() private pure returns (address[7] memory wallets, uint128[7] memory amounts) {
        amounts = [
            uint128(700_000 ether),
            700_000 ether,
            700_000 ether,
            650_000 ether,
            650_000 ether,
            650_000 ether,
            950_000 ether
        ];
        for (uint160 i; i < wallets.length; ++i) {
            wallets[i] = address(0x10000 + i);
        }
    }

    function rehearse(Factory factory, uint64 start) internal {
        (address[7] memory wallets, uint128[7] memory amounts) = syntheticGrants();
        address safe = factory.admin();
        XMetroCore core = XMetroCore(address(factory.xMetro()));
        IERC20 metro = IERC20(address(core.METRO()));
        uint256 metroBefore = metro.balanceOf(safe);
        uint256 sharesBefore = core.balanceOf(safe);
        assertGe(metroBefore, TOTAL);
        vm.startPrank(safe);
        uint256 before = gasleft();
        metro.approve(address(core), TOTAL);
        core.stake(TOTAL);
        core.approve(address(factory), TOTAL);
        for (uint256 i; i < wallets.length; ++i) {
            factory.create(bytes32(i + 1), wallets[i], amounts[i], start);
        }
        uint256 gasUsed = before - gasleft();
        vm.stopPrank();
        emit log_named_uint("Gas for ten funding calls", gasUsed);
        assertLt(gasUsed, 16_000_000);
        assertEq(metro.balanceOf(safe), metroBefore - TOTAL);
        assertEq(core.balanceOf(safe), sharesBefore);
        assertEq(core.balanceOf(address(factory)), 0);
        assertEq(metro.allowance(safe, address(core)), 0);
        assertEq(core.allowance(safe, address(factory)), 0);

        vm.warp(CLIFF);
        (Grant.Summary[] memory rows,, uint256 total) = factory.listGrants(0, 50, Factory.Filter.All);
        assertEq(total, wallets.length);
        uint256 firstPayment;
        uint256 funded;
        for (uint256 i; i < wallets.length; ++i) {
            Grant.Summary memory row = rows[i];
            assertEq(row.id, bytes32(i + 1));
            assertEq(row.beneficiary, wallets[i]);
            assertEq(row.grant, factory.grantAt(wallets[i], 0));
            assertEq(row.start, START);
            assertEq(row.cliff, CLIFF);
            assertEq(row.end, END);
            assertEq(row.allocation, amounts[i]);
            assertEq(core.balanceOf(row.grant), amounts[i]);
            assertEq(row.releasable, amounts[i] / 6);
            assertFalse(row.autocompoundEnabled);
            firstPayment += row.releasable;
            funded += row.allocation;
        }
        assertEq(firstPayment, 833_333_333_333_333_333_333_330);
        assertEq(funded, TOTAL);
    }
}
