// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

abstract contract LedgerScript is Script {
    struct Config {
        IERC20 claimToken;
        address treasury;
    }

    function _config() internal view returns (Config memory) {
        return Config(IERC20(vm.envAddress("CLAIM_TOKEN")), vm.envAddress("TREASURY"));
    }

    function _readLedger() internal view returns (address[] memory accounts, uint256[] memory amounts) {
        string[] memory lines = vm.split(vm.readFile(vm.envOr("LEDGER_PATH", string("ledger/ledger.csv"))), "\n");
        require(keccak256(bytes(lines[0])) == keccak256("address,amount"), "ledger header must be address,amount");

        accounts = new address[](lines.length - 1);
        amounts = new uint256[](lines.length - 1);
        uint256 rows;
        for (uint256 i = 1; i < lines.length; ++i) {
            if (bytes(lines[i]).length == 0) continue;
            string[] memory cells = vm.split(lines[i], ",");
            require(cells.length == 2, string.concat("malformed ledger row: ", lines[i]));
            uint256 amount = vm.parseUint(cells[1]);
            if (amount == 0) continue;
            address account = vm.parseAddress(cells[0]);
            for (uint256 j; j < rows; ++j) {
                if (accounts[j] == account) revert(string.concat("duplicate ledger row for ", vm.toString(account)));
            }
            accounts[rows] = account;
            amounts[rows] = amount;
            ++rows;
        }
        assembly {
            mstore(accounts, rows)
            mstore(amounts, rows)
        }
    }
}
