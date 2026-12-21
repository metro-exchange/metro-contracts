// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Schedule, TimeUnit} from "../src/VestingSchedule.sol";

abstract contract ScheduleFixtures {
    uint64 internal constant START = 1_797_854_400;
    uint64 internal constant CLIFF = 1_813_579_200;
    uint64 internal constant END = 1_892_548_800;

    function ethereumSchedule() internal pure returns (Schedule memory) {
        return Schedule(TimeUnit.CalendarMonths, 6, 30, 1, 6);
    }

    function baseSchedule() internal pure returns (Schedule memory) {
        return Schedule(TimeUnit.Seconds, 360, 720, 1, 6);
    }
}
