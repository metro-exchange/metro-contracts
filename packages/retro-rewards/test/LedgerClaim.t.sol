// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {LedgerClaim} from "../src/LedgerClaim.sol";

contract LedgerClaimTest is Test {
    address constant TREASURY = address(0x7EA5);
    address constant BURN_VAULT = address(0xB0A7);
    address constant ALICE = address(0xA11CE);
    address constant BOB = address(0xB0B);
    address constant OUTSIDER = address(0xBAD);
    uint256 constant TOTAL = 1000;

    ERC20Mock token;
    LedgerClaim claim;

    function setUp() public {
        token = new ERC20Mock();
        claim = new LedgerClaim(token, TREASURY, BURN_VAULT, address(this));
    }

    function _rows() internal pure returns (address[] memory accounts, uint256[] memory amounts) {
        accounts = new address[](4);
        amounts = new uint256[](4);
        (accounts[0], amounts[0]) = (ALICE, 100);
        (accounts[1], amounts[1]) = (BOB, 200);
        (accounts[2], amounts[2]) = (TREASURY, 300);
        (accounts[3], amounts[3]) = (BURN_VAULT, 400);
    }

    function _one(address account) internal pure returns (address[] memory accounts) {
        accounts = new address[](1);
        accounts[0] = account;
    }

    function _two(address a, address b) internal pure returns (address[] memory accounts) {
        accounts = new address[](2);
        (accounts[0], accounts[1]) = (a, b);
    }

    function _amount(uint256 value) internal pure returns (uint256[] memory amounts) {
        amounts = new uint256[](1);
        amounts[0] = value;
    }

    function _loadRows() internal {
        (address[] memory accounts, uint256[] memory amounts) = _rows();
        claim.load(accounts, amounts);
    }

    function _finalizeFunded() internal {
        _loadRows();
        token.mint(address(claim), TOTAL);
        claim.finalize();
    }

    function test_ConstructorRevertsOnZeroAddresses() public {
        vm.expectRevert(LedgerClaim.ZeroAddress.selector);
        new LedgerClaim(IERC20(address(0)), TREASURY, BURN_VAULT, address(this));
        vm.expectRevert(LedgerClaim.ZeroAddress.selector);
        new LedgerClaim(token, address(0), BURN_VAULT, address(this));
        vm.expectRevert(LedgerClaim.ZeroAddress.selector);
        new LedgerClaim(token, TREASURY, address(0), address(this));
    }

    function test_ConstructorStoresConfig() public view {
        assertEq(address(claim.claimToken()), address(token));
        assertEq(claim.treasury(), TREASURY);
        assertEq(claim.burnVault(), BURN_VAULT);
        assertEq(claim.owner(), address(this));
    }

    function test_LoadStoresRowsTotalsAndEvents() public {
        (address[] memory accounts, uint256[] memory amounts) = _rows();
        for (uint256 i; i < accounts.length; ++i) {
            vm.expectEmit(address(claim));
            emit LedgerClaim.Allocated(accounts[i], amounts[i]);
        }
        claim.load(accounts, amounts);

        for (uint256 i; i < accounts.length; ++i) {
            assertEq(claim.allocation(accounts[i]), amounts[i]);
        }
        assertEq(claim.totalAllocated(), TOTAL);
        assertEq(claim.accountCount(), 4);
        assertFalse(claim.finalized());
    }

    function test_LoadAccumulatesAcrossBatches() public {
        claim.load(_one(ALICE), _amount(100));
        claim.load(_one(BOB), _amount(200));
        assertEq(claim.totalAllocated(), 300);
        assertEq(claim.accountCount(), 2);
    }

    function test_LoadRevertsOnDuplicateWithinBatch() public {
        uint256[] memory amounts = new uint256[](2);
        (amounts[0], amounts[1]) = (1, 2);
        vm.expectRevert(abi.encodeWithSelector(LedgerClaim.AlreadyAllocated.selector, ALICE));
        claim.load(_two(ALICE, ALICE), amounts);
    }

    function test_LoadRevertsOnDuplicateAcrossBatches() public {
        claim.load(_one(ALICE), _amount(100));
        vm.expectRevert(abi.encodeWithSelector(LedgerClaim.AlreadyAllocated.selector, ALICE));
        claim.load(_one(ALICE), _amount(5));
    }

    function test_LoadRevertsOnZeroAmount() public {
        vm.expectRevert(LedgerClaim.ZeroAmount.selector);
        claim.load(_one(ALICE), _amount(0));
    }

    function test_LoadRevertsOnZeroAddress() public {
        vm.expectRevert(LedgerClaim.ZeroAddress.selector);
        claim.load(_one(address(0)), _amount(1));
    }

    function test_LoadRevertsOnLengthMismatch() public {
        vm.expectRevert(LedgerClaim.LengthMismatch.selector);
        claim.load(_two(ALICE, BOB), _amount(1));
    }

    function test_LoadRevertsForNonOwner() public {
        vm.prank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.load(_one(ALICE), _amount(1));
    }

    function test_ClaimAndDistributeRevertBeforeFinalize() public {
        _loadRows();
        token.mint(address(claim), TOTAL);
        vm.prank(ALICE);
        vm.expectRevert(LedgerClaim.NotFinalized.selector);
        claim.claim();
        vm.expectRevert(LedgerClaim.NotFinalized.selector);
        claim.distribute(_one(ALICE));
    }

    function test_FinalizeFreezesLedger() public {
        _loadRows();
        vm.expectEmit(address(claim));
        emit LedgerClaim.Finalized(TOTAL, 4);
        claim.finalize();

        assertTrue(claim.finalized());
        vm.expectRevert(LedgerClaim.AlreadyFinalized.selector);
        claim.load(_one(OUTSIDER), _amount(1));
        vm.expectRevert(LedgerClaim.AlreadyFinalized.selector);
        claim.finalize();
    }

    function test_FinalizeRevertsForNonOwner() public {
        vm.prank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.finalize();
    }

    function test_ClaimPaysCallerOnceAndKeepsAllocation() public {
        _finalizeFunded();

        vm.expectEmit(address(claim));
        emit LedgerClaim.Claimed(ALICE, 100);
        vm.prank(ALICE);
        claim.claim();

        assertEq(token.balanceOf(ALICE), 100);
        assertTrue(claim.claimed(ALICE));
        assertEq(claim.allocation(ALICE), 100);
        assertEq(claim.totalClaimed(), 100);

        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(LedgerClaim.AlreadyClaimed.selector, ALICE));
        claim.claim();
    }

    function test_ClaimRevertsWithoutAllocation() public {
        _finalizeFunded();
        vm.prank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(LedgerClaim.NoAllocation.selector, OUTSIDER));
        claim.claim();
    }

    function test_TreasuryAndBurnVaultClaimThemselves() public {
        _finalizeFunded();
        vm.prank(TREASURY);
        claim.claim();
        vm.prank(BURN_VAULT);
        claim.claim();
        assertEq(token.balanceOf(TREASURY), 300);
        assertEq(token.balanceOf(BURN_VAULT), 400);
        assertEq(claim.allocation(TREASURY), 300);
        assertEq(claim.allocation(BURN_VAULT), 400);
    }

    function test_DistributePaysEachAccountToItself() public {
        _finalizeFunded();
        (address[] memory accounts, uint256[] memory amounts) = _rows();
        claim.distribute(accounts);

        for (uint256 i; i < accounts.length; ++i) {
            assertEq(token.balanceOf(accounts[i]), amounts[i]);
            assertTrue(claim.claimed(accounts[i]));
        }
        assertEq(claim.totalClaimed(), TOTAL);
        assertEq(token.balanceOf(address(claim)), 0);
    }

    function test_DistributeSkipsAlreadyClaimed() public {
        _finalizeFunded();
        vm.prank(ALICE);
        claim.claim();

        claim.distribute(_two(ALICE, BOB));

        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(BOB), 200);
        assertEq(claim.totalClaimed(), 300);
    }

    function test_DistributeRevertsOnAccountWithoutRow() public {
        _finalizeFunded();
        vm.expectRevert(abi.encodeWithSelector(LedgerClaim.NoAllocation.selector, OUTSIDER));
        claim.distribute(_two(ALICE, OUTSIDER));
        assertFalse(claim.claimed(ALICE));
    }

    function test_DistributeRevertsWhenRecipientCannotReceive() public {
        _finalizeFunded();
        vm.mockCallRevert(address(token), abi.encodeCall(IERC20.transfer, (BOB, 200)), "blacklisted");

        vm.expectRevert("blacklisted");
        claim.distribute(_two(ALICE, BOB));
        assertFalse(claim.claimed(ALICE));

        claim.distribute(_one(ALICE));
        assertEq(token.balanceOf(ALICE), 100);
        assertFalse(claim.claimed(BOB));
    }

    function test_DistributeRevertsForNonOwner() public {
        _finalizeFunded();
        vm.prank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.distribute(_one(ALICE));
    }

    function test_PauseBlocksClaimUntilUnpaused() public {
        _finalizeFunded();
        claim.pause();
        vm.prank(ALICE);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        claim.claim();

        claim.unpause();
        vm.prank(ALICE);
        claim.claim();
        assertEq(token.balanceOf(ALICE), 100);
    }

    function test_PauseKeepsLoadBeforeFinalize() public {
        claim.pause();
        _loadRows();
        assertEq(claim.totalAllocated(), TOTAL);
    }

    function test_PauseKeepsDistributeAndWithdraw() public {
        _finalizeFunded();
        claim.pause();
        claim.distribute(_one(ALICE));
        claim.withdraw(token, OUTSIDER, 10);
        assertEq(token.balanceOf(ALICE), 100);
        assertEq(token.balanceOf(OUTSIDER), 10);
    }

    function test_PauseRevertsForNonOwner() public {
        vm.startPrank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.pause();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.unpause();
        vm.stopPrank();
    }

    function test_UnderfundedClaimRevertsUntilRefunded() public {
        _loadRows();
        token.mint(address(claim), 50);
        claim.finalize();

        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(claim), 50, 100));
        claim.claim();
        assertFalse(claim.claimed(ALICE));
        assertEq(claim.totalClaimed(), 0);

        token.mint(address(claim), 50);
        vm.prank(ALICE);
        claim.claim();
        assertEq(token.balanceOf(ALICE), 100);
    }

    function test_WithdrawBelowOwedBlocksClaim() public {
        _finalizeFunded();
        claim.withdraw(token, OUTSIDER, 950);

        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(claim), 50, 100));
        claim.claim();
        assertFalse(claim.claimed(ALICE));
        assertEq(claim.totalClaimed(), 0);
    }

    function test_WithdrawPullsAnyToken() public {
        ERC20Mock other = new ERC20Mock();
        other.mint(address(claim), 7);
        token.mint(address(claim), TOTAL);

        vm.expectEmit(address(claim));
        emit LedgerClaim.Withdrawn(token, OUTSIDER, TOTAL);
        claim.withdraw(token, OUTSIDER, TOTAL);
        vm.expectEmit(address(claim));
        emit LedgerClaim.Withdrawn(other, OUTSIDER, 7);
        claim.withdraw(other, OUTSIDER, 7);

        assertEq(token.balanceOf(OUTSIDER), TOTAL);
        assertEq(other.balanceOf(OUTSIDER), 7);
    }

    function test_WithdrawRevertsForNonOwner() public {
        token.mint(address(claim), TOTAL);
        vm.prank(OUTSIDER);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, OUTSIDER));
        claim.withdraw(token, OUTSIDER, TOTAL);
    }

    function test_PendingOwnerCannotActBeforeAccept() public {
        address safe = address(0x5AFE);
        claim.transferOwnership(safe);
        assertEq(claim.owner(), address(this));
        assertEq(claim.pendingOwner(), safe);

        vm.prank(safe);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, safe));
        claim.finalize();

        vm.prank(safe);
        claim.acceptOwnership();
        assertEq(claim.owner(), safe);
        vm.prank(safe);
        claim.finalize();
    }

    function testFuzz_ClaimAllInAnyOrderDrainsBalance(uint256[] memory rawAmounts, uint256 seed) public {
        uint256 n = bound(rawAmounts.length, 1, 40);
        address[] memory accounts = new address[](n);
        uint256[] memory amounts = new uint256[](n);
        uint256 total;
        for (uint256 i; i < n; ++i) {
            accounts[i] = address(uint160(0x10000 + i));
            amounts[i] = bound(i < rawAmounts.length ? rawAmounts[i] : i, 1, 1e30);
            total += amounts[i];
        }
        claim.load(accounts, amounts);
        token.mint(address(claim), total);
        claim.finalize();

        for (uint256 i = n - 1; i > 0; --i) {
            uint256 j = uint256(keccak256(abi.encode(seed, i))) % (i + 1);
            (accounts[i], accounts[j]) = (accounts[j], accounts[i]);
        }
        for (uint256 i; i < n; ++i) {
            vm.prank(accounts[i]);
            claim.claim();
        }

        assertEq(claim.totalClaimed(), claim.totalAllocated());
        assertEq(claim.totalAllocated(), total);
        assertEq(token.balanceOf(address(claim)), 0);
    }
}
