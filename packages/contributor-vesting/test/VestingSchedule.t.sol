// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";
import {VestingSchedule, Schedule} from "../src/VestingSchedule.sol";
import {ScheduleFixtures} from "./ScheduleFixtures.sol";

contract VestingScheduleTest is Test, ScheduleFixtures {
    using VestingSchedule for Schedule;

    function test_EthereumUsesCalendarMonthsFromMigrationStart() public pure {
        (uint64 cliff, uint64 end) = ethereumSchedule().dates(START);
        assertEq(cliff, CLIFF);
        assertEq(end, END);
    }

    function test_ClippedFebruaryDoesNotShortenTheGrant() public pure {
        // 31 Aug 2027 at 12:00:37 UTC -> 29 Feb 2028 -> 31 Aug 2030.
        (uint64 cliff, uint64 end) = ethereumSchedule().dates(1_819_713_637);
        assertEq(cliff, 1_835_438_437);
        assertEq(end, 1_914_408_037);
    }

    function test_LeapDayStartClampsAtEnd() public pure {
        (uint64 cliff, uint64 end) = ethereumSchedule().dates(1_835_438_400);
        assertEq(cliff, 1_851_163_200); // 29 Aug 2028
        assertEq(end, 1_930_046_400);
    }

    function test_GregorianCenturyRules() public pure {
        (uint64 leap,) = ethereumSchedule().dates(936_100_800);
        (uint64 ordinary,) = ethereumSchedule().dates(4_091_860_800);
        assertEq(leap, 951_825_600); // 29 Feb 2000
        assertEq(ordinary, 4_107_499_200); // 28 Feb 2100
    }

    function test_SecondsStartAtLastRepresentableSchedule() public pure {
        (uint64 cliff, uint64 end) = baseSchedule().dates(type(uint64).max - 1080);
        assertEq(cliff, type(uint64).max - 720);
        assertEq(end, type(uint64).max);
    }

    function testFuzz_UtcTimeAndMonthLengthsAcrossCycles(uint64 start) public pure {
        start = uint64(bound(start, 1, type(uint64).max - 1096 days));
        (uint64 cliff, uint64 end) = ethereumSchedule().dates(start);
        assertEq(cliff % 1 days, start % 1 days);
        assertEq(end % 1 days, start % 1 days);
        assertGe(cliff - start, 181 days);
        assertLe(cliff - start, 184 days);
        assertGe(end - start, 1095 days);
        assertLe(end - start, 1096 days);
    }
}
