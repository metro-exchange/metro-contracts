// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {DateTimeLib} from "solady/utils/DateTimeLib.sol";

enum TimeUnit {
    CalendarMonths,
    Seconds
}

struct Schedule {
    TimeUnit unit;
    uint64 cliffLength;
    uint64 linearLength;
    uint32 unlockNumerator;
    uint32 unlockDenominator;
}

library VestingSchedule {
    error InvalidDates();

    function dates(Schedule memory rules, uint64 start) internal pure returns (uint64 cliff, uint64 end) {
        uint256 duration = uint256(rules.cliffLength) + rules.linearLength;
        uint256 cliffTime;
        uint256 endTime;
        if (rules.unit == TimeUnit.CalendarMonths) {
            cliffTime = _addMonths(start, rules.cliffLength);
            endTime = _addMonths(start, duration);
        } else {
            cliffTime = uint256(start) + rules.cliffLength;
            endTime = uint256(start) + duration;
        }
        if (start == 0 || cliffTime <= start || endTime <= cliffTime || endTime > type(uint64).max) {
            revert InvalidDates();
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        return (uint64(cliffTime), uint64(endTime));
    }

    /// @dev Gregorian dates repeat every 400 years. Reduce both inputs to keep DateTimeLib
    /// inside its supported range even at the upper end of uint64 timestamps.
    function _addMonths(uint256 start, uint256 count) private pure returns (uint256) {
        uint256 cycle = 146_097 days;
        uint256 withinCycle = start % cycle;
        uint256 fullCycles = count / 4800;
        return start - withinCycle + fullCycles * cycle + DateTimeLib.addMonths(withinCycle, count % 4800);
    }
}
