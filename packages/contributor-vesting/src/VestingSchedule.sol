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

    /// @dev Compute both dates from the original start so a short cliff month never shifts the end.
    function dates(Schedule memory rules, uint64 start) internal pure returns (uint64 cliff, uint64 end) {
        uint256 duration = uint256(rules.cliffLength) + rules.linearLength;
        uint256 c;
        uint256 e;
        if (rules.unit == TimeUnit.CalendarMonths) {
            c = _addMonths(start, rules.cliffLength);
            e = _addMonths(start, duration);
        } else {
            c = uint256(start) + rules.cliffLength;
            e = uint256(start) + duration;
        }
        if (start == 0 || c <= start || e <= c || e > type(uint64).max) revert InvalidDates();
        // Both dates fit because c < e and e was checked above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return (uint64(c), uint64(e));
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
