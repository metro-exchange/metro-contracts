// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {LedgerClaim} from "../src/LedgerClaim.sol";
import {DeployLedgerClaim} from "../script/DeployLedgerClaim.s.sol";
import {VerifyLedgerClaim} from "../script/VerifyLedgerClaim.s.sol";

contract LedgerScriptsTest is Test {
    address constant TREASURY = 0x0000000000000000000000000000000000007EA5;
    address constant OUTSIDER = address(0xBAD);

    ERC20Mock token;
    VerifyLedgerClaim verifier;

    function setUp() public {
        token = new ERC20Mock();
        verifier = new VerifyLedgerClaim();
        vm.setEnv("LEDGER_PATH", "test/fixtures/ledger.csv");
        vm.setEnv("CLAIM_TOKEN", vm.toString(address(token)));
        vm.setEnv("TREASURY", vm.toString(TREASURY));
    }

    function _fixtureRows() internal pure returns (address[] memory accounts, uint256[] memory amounts) {
        accounts = new address[](3);
        amounts = new uint256[](3);
        (accounts[0], amounts[0]) = (address(0xA11CE), 1500000);
        (accounts[1], amounts[1]) = (address(0xB0B), 250000000);
        (accounts[2], amounts[2]) = (address(0xC0FFEE), 1);
    }

    function _deploy(IERC20 claimToken, address treasury, address[] memory accounts, uint256[] memory amounts)
        internal
        returns (LedgerClaim claim)
    {
        claim = new LedgerClaim(claimToken, treasury, address(this));
        claim.load(accounts, amounts);
    }

    function _verify(LedgerClaim claim) internal {
        vm.setEnv("LEDGER_CLAIM", vm.toString(address(claim)));
        verifier.run();
    }

    function _expectVerifyRevert(LedgerClaim claim, string memory reason) internal {
        vm.setEnv("LEDGER_CLAIM", vm.toString(address(claim)));
        vm.expectRevert(bytes(reason));
        verifier.run();
    }

    // vm.setEnv is process-wide; keep every scenario in one test so parallel tests cannot interleave env values.
    function test_DeployLoadsLedgerAndVerifyRejectsEveryMismatch() public {
        (address[] memory accounts, uint256[] memory amounts) = _fixtureRows();

        LedgerClaim deployed = new DeployLedgerClaim().run();
        for (uint256 i; i < accounts.length; ++i) {
            assertEq(deployed.allocation(accounts[i]), amounts[i]);
        }
        assertEq(deployed.allocation(address(0xdead)), 0);
        assertEq(deployed.allocation(TREASURY), 0);
        assertEq(deployed.treasury(), TREASURY);
        assertEq(deployed.accountCount(), 3);
        assertEq(deployed.totalAllocated(), 1500000 + 250000000 + 1);
        assertEq(deployed.owner(), DEFAULT_SENDER);
        assertFalse(deployed.finalized());
        _verify(deployed);

        _verify(_deploy(token, TREASURY, accounts, amounts));

        _expectVerifyRevert(_deploy(token, OUTSIDER, accounts, amounts), "treasury mismatch");
        _expectVerifyRevert(_deploy(new ERC20Mock(), TREASURY, accounts, amounts), "claimToken mismatch");

        LedgerClaim extraRow = _deploy(token, TREASURY, accounts, amounts);
        extraRow.load(_single(OUTSIDER), _single(1));
        _expectVerifyRevert(extraRow, "accountCount mismatch");

        amounts[2] = 2;
        _expectVerifyRevert(
            _deploy(token, TREASURY, accounts, amounts),
            string.concat("allocation mismatch for ", vm.toString(address(0xC0FFEE)))
        );

        assembly {
            mstore(accounts, 2)
            mstore(amounts, 2)
        }
        _expectVerifyRevert(
            _deploy(token, TREASURY, accounts, amounts),
            string.concat("allocation mismatch for ", vm.toString(address(0xC0FFEE)))
        );

        accounts = new address[](4);
        amounts = new uint256[](4);
        (accounts[0], amounts[0]) = (address(0xB0B), 10);
        (accounts[1], amounts[1]) = (address(0xC0FFEE), 20);
        (accounts[2], amounts[2]) = (address(0xA11CE), 30);
        (accounts[3], amounts[3]) = (OUTSIDER, 30);
        vm.setEnv("LEDGER_PATH", "test/fixtures/ledger-duplicate.csv");
        _expectVerifyRevert(
            _deploy(token, TREASURY, accounts, amounts),
            string.concat("duplicate ledger row for ", vm.toString(address(0xA11CE)))
        );
    }

    function _single(address account) internal pure returns (address[] memory accounts) {
        accounts = new address[](1);
        accounts[0] = account;
    }

    function _single(uint256 amount) internal pure returns (uint256[] memory amounts) {
        amounts = new uint256[](1);
        amounts[0] = amount;
    }
}
