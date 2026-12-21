// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {DeployContributorVesting as Deploy} from "../script/DeployContributorVesting.s.sol";
import {ContributorVestingFactory as Factory} from "../src/ContributorVestingFactory.sol";
import {BatchRehearsal} from "../test/BatchRehearsal.sol";

interface IMigrationClock {
    function migrationStartTime() external view returns (uint64);
}

contract EthereumVestingForkTest is BatchRehearsal {
    function test_SafeFundsSevenGrantsFromExistingMetroBalance() public {
        vm.createSelectFork(vm.envString("ETHEREUM_RPC_URL"), vm.envOr("VESTING_ETHEREUM_BLOCK", uint256(26_680_176)));
        emit log_named_uint("Ethereum block", block.number);
        Factory factory = new Deploy().run(1);
        uint64 start = IMigrationClock(0x8b0CF3e41cf0E91D1657a7de148A0555Ac598026).migrationStartTime();
        rehearse(factory, start);
    }
}
