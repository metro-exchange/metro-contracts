// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {CommissionVault} from "../contracts/CommissionVault.sol";
import {ICommissionVault} from "../contracts/interfaces/ICommissionVault.sol";
import {MockToken, FakeXMetro, MockSwapExecutor} from "./mocks/PayoutTokenMocks.sol";

contract CommissionVaultPayoutTokenTest is Test {
    CommissionVault vault;
    MockToken usdc;
    MockToken metro;
    MockToken wbtc;
    FakeXMetro xMetroToken;
    MockSwapExecutor executor;

    address owner = address(this);
    address operator = makeAddr("operator");
    address guardian = makeAddr("guardian");
    address affiliate1 = makeAddr("affiliate1");
    address affiliate2 = makeAddr("affiliate2");
    address affiliate3 = makeAddr("affiliate3");

    address xMetro;
    address other;
    uint256 constant MIN_CLAIM = 50e6;

    string constant CODE_A = "CODE_A";
    string constant CODE_B = "CODE_B";
    string constant CODE_C = "CODE_C";
    bytes32 constant CODE_A_HASH = keccak256("CODE_A");
    bytes32 constant CODE_B_HASH = keccak256("CODE_B");

    function setUp() public {
        usdc = new MockToken("USDC");
        metro = new MockToken("METRO");
        wbtc = new MockToken("WBTC");
        xMetroToken = new FakeXMetro(address(metro));
        xMetro = address(xMetroToken);
        other = address(wbtc);

        executor = new MockSwapExecutor();

        vault = new CommissionVault(
            address(usdc), makeAddr("distributor"), operator, guardian, 1000e6, 10000e6, false, 1 hours, 1 hours
        );
        vault.setMinClaimAmount(MIN_CLAIM);
        vault.setSwapExecutor(address(executor), xMetro);
        vault.setPayoutTokenAllowed(xMetro, true);
        vault.setPayoutTokenAllowed(other, true);
        vault.setPayoutTokenMinAmount(xMetro, MIN_CLAIM);
        vault.setPayoutTokenMinAmount(other, MIN_CLAIM);

        _settle(CODE_A, affiliate1, 100e6);
        _settle(CODE_B, affiliate2, 60e6);
        _settle(CODE_C, affiliate3, 30e6);
        usdc.mint(address(vault), 190e6);
    }

    // ── Helpers ─────────────────────────────────────────────

    function _settle(string memory code, address addr, uint256 amount) internal {
        if (vault.payoutAddress(keccak256(bytes(code))) == address(0)) {
            vault.ownerRegisterCode(code, addr);
        }
        string[] memory codes = new string[](1);
        codes[0] = code;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        vm.prank(operator);
        vault.proposeSettlement(codes, amounts);
        vm.warp(block.timestamp + vault.settlementTimelock());
        vault.activateSettlement();
    }

    function _codes() internal pure returns (string[] memory codes) {
        codes = new string[](3);
        codes[0] = CODE_A;
        codes[1] = CODE_B;
        codes[2] = CODE_C;
    }

    function _prefer(address affiliate, string memory code, address token) internal {
        vm.prank(affiliate);
        vault.setPayoutToken(code, token);
    }

    function _optInAll(address token) internal {
        _prefer(affiliate1, CODE_A, token);
        _prefer(affiliate2, CODE_B, token);
        _prefer(affiliate3, CODE_C, token);
    }

    function _convert(address token, string[] memory codes) internal {
        vm.prank(operator);
        vault.convertEligible(token, codes, 1, block.timestamp + 1, "route");
    }

    function _claimConverted(address affiliate, string memory code) internal {
        vm.prank(affiliate);
        vault.claimConverted(code, 1, block.timestamp + 1, "route");
    }

    function _assertVaultHoldsNoOutput() internal view {
        assertEq(metro.balanceOf(address(vault)), 0);
        assertEq(xMetroToken.balanceOf(address(vault)), 0);
        assertEq(wbtc.balanceOf(address(vault)), 0);
        assertEq(metro.allowance(address(vault), xMetro), 0);
        assertEq(usdc.allowance(address(vault), address(executor)), 0);
    }

    // ── Owner setters ───────────────────────────────────────

    function test_setSwapExecutor_onlyOwner() public {
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        vault.setSwapExecutor(address(1), address(2));
    }

    function test_setSwapExecutor_setsBothAndEmits() public {
        vm.expectEmit(false, false, false, true);
        emit ICommissionVault.SwapExecutorSet(address(1), address(2));
        vault.setSwapExecutor(address(1), address(2));
        assertEq(vault.swapExecutor(), address(1));
        assertEq(vault.xMetro(), address(2));
    }

    function test_setPayoutTokenAllowed_onlyOwner() public {
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        vault.setPayoutTokenAllowed(xMetro, false);
    }

    function test_setPayoutTokenAllowed_rejectsZeroToken() public {
        vm.expectRevert(ICommissionVault.ZeroPayoutToken.selector);
        vault.setPayoutTokenAllowed(address(0), true);
    }

    function test_setPayoutTokenAllowed_emits() public {
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.PayoutTokenAllowed(xMetro, false);
        vault.setPayoutTokenAllowed(xMetro, false);
        assertFalse(vault.payoutTokenAllowed(xMetro));
    }

    function test_setPayoutTokenMinAmount_onlyOwner() public {
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        vault.setPayoutTokenMinAmount(xMetro, 1e6);
    }

    function test_setPayoutTokenMinAmount_rejectsZeroToken() public {
        vm.expectRevert(ICommissionVault.ZeroPayoutToken.selector);
        vault.setPayoutTokenMinAmount(address(0), 1e6);
    }

    function test_setPayoutTokenMinAmount_rejectsAboveCap() public {
        uint256 cap = vault.MAX_MIN_CLAIM_AMOUNT();
        vm.expectRevert(ICommissionVault.ExceedsMaxMinClaim.selector);
        vault.setPayoutTokenMinAmount(xMetro, cap + 1);
    }

    function test_setPayoutTokenMinAmount_setsAndEmits() public {
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.PayoutTokenMinAmountUpdated(xMetro, MIN_CLAIM, 25e6);
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        assertEq(vault.payoutTokenMinAmount(xMetro), 25e6);
        assertEq(vault.payoutTokenMinAmount(other), MIN_CLAIM);
        assertEq(vault.minClaimAmount(), MIN_CLAIM);
    }

    // ── Affiliate preference ────────────────────────────────

    function test_setPayoutToken_setsAndEmits() public {
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.PayoutTokenSet(CODE_A_HASH, xMetro);
        _prefer(affiliate1, CODE_A, xMetro);
        assertEq(vault.payoutToken(CODE_A_HASH), xMetro);
    }

    function test_setPayoutToken_wrongSender() public {
        vm.expectRevert(ICommissionVault.WrongSender.selector);
        _prefer(affiliate2, CODE_A, xMetro);
    }

    function test_setPayoutToken_unboundCode() public {
        vm.expectRevert(ICommissionVault.CodeNotOnChain.selector);
        _prefer(affiliate1, "UNBOUND", xMetro);
    }

    function test_setPayoutToken_notAllowed() public {
        vm.expectRevert(ICommissionVault.PayoutTokenNotAllowed.selector);
        _prefer(affiliate1, CODE_A, address(metro));
    }

    function test_setPayoutToken_paused() public {
        vm.prank(guardian);
        vault.pause();
        vm.expectRevert(ICommissionVault.Paused.selector);
        _prefer(affiliate1, CODE_A, xMetro);
    }

    // ── Owner override ──────────────────────────────────────

    function test_ownerSetPayoutToken_onlyOwner() public {
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        vault.ownerSetPayoutToken(CODE_A, xMetro);
    }

    function test_ownerSetPayoutToken_notAllowed() public {
        vm.expectRevert(ICommissionVault.PayoutTokenNotAllowed.selector);
        vault.ownerSetPayoutToken(CODE_A, address(metro));
    }

    function test_ownerSetPayoutToken_worksBeforeBind() public {
        vault.ownerSetPayoutToken("UNBOUND", xMetro);
        assertEq(vault.payoutToken(keccak256("UNBOUND")), xMetro);
    }

    function test_override_winsAndPreferenceResumesWhenCleared() public {
        _prefer(affiliate1, CODE_A, other);

        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.PayoutTokenOverridden(CODE_A_HASH, xMetro);
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        assertEq(vault.payoutToken(CODE_A_HASH), xMetro);

        _prefer(affiliate1, CODE_A, address(0));
        assertEq(vault.payoutToken(CODE_A_HASH), xMetro);
        _prefer(affiliate1, CODE_A, other);

        vault.ownerSetPayoutToken(CODE_A, address(0));
        assertEq(vault.payoutToken(CODE_A_HASH), other);
    }

    function test_dewhitelist_overrideFallsBackToUsdcNotPreference() public {
        _prefer(affiliate1, CODE_A, other);
        vault.ownerSetPayoutToken(CODE_A, xMetro);

        vault.setPayoutTokenAllowed(xMetro, false);
        assertEq(vault.payoutToken(CODE_A_HASH), address(0));

        vm.prank(affiliate1);
        vault.claim(CODE_A);
        assertEq(usdc.balanceOf(affiliate1), 100e6);
    }

    function test_dewhitelist_preferenceFallsBackToUsdc() public {
        _prefer(affiliate1, CODE_A, other);

        vault.setPayoutTokenAllowed(other, false);
        assertEq(vault.payoutToken(CODE_A_HASH), address(0));

        vm.prank(affiliate1);
        vault.claim(CODE_A);
        assertEq(usdc.balanceOf(affiliate1), 100e6);
    }

    // ── USDC paths closed to payout-token codes ─────────────

    function test_claim_revertsForPayoutTokenCode() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.PaidInToken.selector);
        vault.claim(CODE_A);
    }

    function test_claim_reopensAfterSwitchBackToUsdc() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _prefer(affiliate1, CODE_A, address(0));
        vm.prank(affiliate1);
        vault.claim(CODE_A);
        assertEq(usdc.balanceOf(affiliate1), 100e6);
    }

    function test_distributeEligible_skipsPayoutTokenCode() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.prank(operator);
        vault.distributeEligible(_codes());
        assertEq(usdc.balanceOf(affiliate1), 0);
        assertEq(usdc.balanceOf(affiliate2), 60e6);
        assertEq(vault.totalClaimed(), 60e6);
    }

    function test_ownerDistribute_skipsPayoutTokenCode() public {
        vault.ownerSetPayoutToken(CODE_B, xMetro);
        vault.ownerDistribute(_codes());
        assertEq(usdc.balanceOf(affiliate1), 100e6);
        assertEq(usdc.balanceOf(affiliate2), 0);
        assertEq(usdc.balanceOf(affiliate3), 30e6);
        assertEq(vault.totalClaimed(), 130e6);
    }

    // ── convertEligible: xMETRO ─────────────────────────────

    function test_convertEligible_xMetro_paysXMetroProRata() public {
        _optInAll(xMetro);

        vm.expectEmit(true, true, false, true);
        emit ICommissionVault.CommissionClaimed(CODE_A_HASH, affiliate1, 100e6, 100e6);
        vm.expectEmit(true, true, false, true);
        emit ICommissionVault.CommissionClaimed(CODE_B_HASH, affiliate2, 60e6, 60e6);
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.CommissionsConverted(xMetro, 2, 160e6, 160e18);
        _convert(xMetro, _codes());

        assertEq(xMetroToken.balanceOf(affiliate1), 100e18);
        assertEq(xMetroToken.balanceOf(affiliate2), 60e18);
        assertEq(xMetroToken.balanceOf(affiliate3), 0);
        assertEq(metro.balanceOf(xMetro), 160e18);
        assertEq(usdc.balanceOf(address(executor)), 160e6);
        assertEq(vault.claimed(CODE_A_HASH), 100e6);
        assertEq(vault.claimed(CODE_B_HASH), 60e6);
        assertEq(vault.totalClaimed(), 160e6);
        assertEq(vault.requiredReserve(), 30e6);
        assertEq(usdc.balanceOf(address(vault)), 30e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_xMetro_splitsSharesWithRemainderToLargest() public {
        _optInAll(xMetro);
        xMetroToken.setMetroPerShare(3);
        _convert(xMetro, _codes());

        uint256 shares = uint256(160e18) / 3;
        uint256 shareB = shares * 60e6 / 160e6;
        assertEq(xMetroToken.balanceOf(affiliate2), shareB);
        assertEq(xMetroToken.balanceOf(affiliate1), shares - shareB);
        assertGt(xMetroToken.balanceOf(affiliate1), shares * 100e6 / 160e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_skipsIneligibleCodes() public {
        _optInAll(xMetro);
        _prefer(affiliate2, CODE_B, other);
        _settle("UNBOUND_PENDING", affiliate3, 80e6);
        vault.ownerSetPayoutToken("UNBOUND", xMetro);
        vault.ownerSetPayoutToken("UNBOUND_PENDING", xMetro);
        vault.ownerSetPayoutAddress("UNBOUND_PENDING", affiliate2);
        _claimConverted(affiliate1, CODE_A);

        string[] memory codes = new string[](5);
        codes[0] = CODE_A;
        codes[1] = CODE_B;
        codes[2] = CODE_C;
        codes[3] = "UNBOUND";
        codes[4] = "UNBOUND_PENDING";
        _convert(xMetro, codes);

        assertEq(usdc.balanceOf(address(executor)), 100e6);
        assertEq(vault.totalClaimed(), 100e6);
    }

    function test_convertEligible_onlyMatchingCodesConverted() public {
        _prefer(affiliate2, CODE_B, xMetro);
        _convert(xMetro, _codes());
        assertEq(xMetroToken.balanceOf(affiliate2), 60e18);
        assertEq(usdc.balanceOf(address(executor)), 60e6);
        assertEq(vault.claimed(CODE_A_HASH), 0);
        assertEq(vault.totalClaimed(), 60e6);
    }

    function test_convertEligible_allSkipped_noSwap() public {
        vault.setSwapExecutor(address(0), xMetro);
        _convert(xMetro, _codes());
        assertEq(vault.totalClaimed(), 0);
    }

    // ── convertEligible: reverts ────────────────────────────

    function test_convertEligible_emptyBatch() public {
        vm.expectRevert(ICommissionVault.EmptyBatch.selector);
        _convert(xMetro, new string[](0));
    }

    function test_convertEligible_batchTooLarge() public {
        string[] memory codes = new string[](vault.MAX_BATCH_SIZE() + 1);
        vm.expectRevert(ICommissionVault.BatchTooLarge.selector);
        _convert(xMetro, codes);
    }

    function test_convertEligible_zeroToken() public {
        vm.expectRevert(ICommissionVault.ZeroPayoutToken.selector);
        _convert(address(0), _codes());
    }

    function test_convertEligible_onlyOperator() public {
        vm.expectRevert(ICommissionVault.NotOperator.selector);
        vault.convertEligible(xMetro, _codes(), 1, block.timestamp + 1, "route");
    }

    function test_convertEligible_paused() public {
        vm.prank(guardian);
        vault.pause();
        vm.expectRevert(ICommissionVault.Paused.selector);
        _convert(xMetro, _codes());
    }

    function test_convertEligible_noSwapExecutor() public {
        _optInAll(xMetro);
        vault.setSwapExecutor(address(0), xMetro);
        vm.expectRevert(ICommissionVault.NoSwapExecutor.selector);
        _convert(xMetro, _codes());
    }

    function test_convertEligible_underfunded() public {
        _optInAll(xMetro);
        vm.prank(address(vault));
        usdc.transfer(owner, 100e6);
        vm.expectRevert();
        _convert(xMetro, _codes());
    }

    function test_convertEligible_executorSlippageRevertRollsBackAccounting() public {
        _optInAll(xMetro);
        vm.prank(operator);
        vm.expectRevert("Slippage");
        vault.convertEligible(xMetro, _codes(), 160e18 + 1, block.timestamp + 1, "route");
        assertEq(vault.totalClaimed(), 0);
        assertEq(vault.claimed(CODE_A_HASH), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
    }

    function test_convertEligible_vaultChecksItsOwnGain() public {
        _optInAll(xMetro);
        executor.setDeliverShort(true);
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.SlippageExceeded.selector);
        vault.convertEligible(xMetro, _codes(), 160e18, block.timestamp + 1, "route");
    }

    function test_convertEligible_xMetroPaused() public {
        _optInAll(xMetro);
        xMetroToken.setPaused(true);
        vm.expectRevert("xMETRO paused");
        _convert(xMetro, _codes());
    }

    function test_convertEligible_reentrancyRejected() public {
        _optInAll(xMetro);
        _reenterFromExecutor();
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _convert(xMetro, _codes());
    }

    // ── convertEligible: other whitelisted token ────────────

    function test_convertEligible_otherToken_paysTokenProRata() public {
        _optInAll(other);
        executor.setOutPerIn(3);

        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.CommissionsConverted(other, 2, 160e6, 480e6);
        _convert(other, _codes());

        assertEq(wbtc.balanceOf(affiliate1), 300e6);
        assertEq(wbtc.balanceOf(affiliate2), 180e6);
        assertEq(vault.totalClaimed(), 160e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_lowerTokenMinimumPaysCodeBelowUsdcMinimum() public {
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        _optInAll(xMetro);
        _convert(xMetro, _codes());

        assertEq(vault.totalClaimed(), 190e6);
        assertEq(xMetroToken.balanceOf(affiliate3), 30e18);
    }

    function test_convertEligible_higherTokenMinimumSkipsCodeAboveUsdcMinimum() public {
        vault.setPayoutTokenMinAmount(other, 80e6);
        _optInAll(other);
        _convert(other, _codes());

        assertEq(vault.totalClaimed(), 100e6);
        assertEq(wbtc.balanceOf(affiliate2), 0);
    }

    function test_distributeEligible_ignoresTokenMinimum() public {
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        vm.prank(operator);
        vault.distributeEligible(_codes());

        assertEq(usdc.balanceOf(affiliate3), 0);
        assertEq(vault.totalClaimed(), 160e6);
    }

    // ── claimConverted ──────────────────────────────────────

    function test_claimConverted_xMetro() public {
        _prefer(affiliate1, CODE_A, xMetro);

        vm.expectEmit(true, true, false, true);
        emit ICommissionVault.CommissionClaimed(CODE_A_HASH, affiliate1, 100e6, 100e6);
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.CommissionsConverted(xMetro, 1, 100e6, 100e18);
        _claimConverted(affiliate1, CODE_A);

        assertEq(xMetroToken.balanceOf(affiliate1), 100e18);
        assertEq(vault.totalClaimed(), 100e6);
        assertEq(vault.claimed(CODE_A_HASH), 100e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_otherToken() public {
        vault.ownerSetPayoutToken(CODE_A, other);
        _claimConverted(affiliate1, CODE_A);
        assertEq(wbtc.balanceOf(affiliate1), 100e18);
        assertEq(vault.totalClaimed(), 100e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_wrongSender() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.expectRevert(ICommissionVault.WrongSender.selector);
        _claimConverted(affiliate2, CODE_A);
    }

    function test_claimConverted_usdcCode() public {
        vm.expectRevert(ICommissionVault.PaidInUsdc.selector);
        _claimConverted(affiliate1, CODE_A);
    }

    function test_claimConverted_nothingOwed() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _claimConverted(affiliate1, CODE_A);
        vm.expectRevert(ICommissionVault.NothingToClaim.selector);
        _claimConverted(affiliate1, CODE_A);
    }

    function test_claimConverted_belowMinimum() public {
        _prefer(affiliate3, CODE_C, xMetro);
        vm.expectRevert(ICommissionVault.BelowMinimumClaim.selector);
        _claimConverted(affiliate3, CODE_C);
    }

    function test_claimConverted_usesTokenMinimum() public {
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        _prefer(affiliate3, CODE_C, xMetro);
        _claimConverted(affiliate3, CODE_C);
        assertEq(xMetroToken.balanceOf(affiliate3), 30e18);

        vault.setPayoutTokenMinAmount(other, 80e6);
        _prefer(affiliate2, CODE_B, other);
        vm.expectRevert(ICommissionVault.BelowMinimumClaim.selector);
        _claimConverted(affiliate2, CODE_B);
    }

    function test_claimConverted_slippage() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.prank(affiliate1);
        vm.expectRevert("Slippage");
        vault.claimConverted(CODE_A, 100e18 + 1, block.timestamp + 1, "route");
    }

    function test_claimConverted_reentrancyRejected() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _reenterFromExecutor();
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _claimConverted(affiliate1, CODE_A);
    }

    function _reenterFromExecutor() private {
        executor.setReenter(address(vault), abi.encodeCall(vault.claimConverted, (CODE_A, 1, 0, "")));
    }
}
