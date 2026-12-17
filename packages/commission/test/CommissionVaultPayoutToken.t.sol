// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {CommissionVault} from "../contracts/CommissionVault.sol";
import {ICommissionVault} from "../contracts/interfaces/ICommissionVault.sol";
import {MockToken, FeeToken, FakeXMetro, MockSwapExecutor} from "./mocks/PayoutTokenMocks.sol";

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

    function _quote(address token, uint256 usdcIn, uint256 minimum)
        internal
        view
        returns (ICommissionVault.ConversionQuote memory)
    {
        return ICommissionVault.ConversionQuote(token, usdcIn, minimum, block.timestamp + 1);
    }

    function _convert(address token, string[] memory codes, uint256 usdcIn) internal {
        vm.prank(operator);
        vault.convertEligible(codes, _quote(token, usdcIn, 1), "route");
    }

    function _claimConverted(address affiliate, string memory code, address token, uint256 usdcIn) internal {
        vm.prank(affiliate);
        vault.claimConverted(code, _quote(token, usdcIn, 1), "route");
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
        address replacement = address(new MockSwapExecutor());
        address staking = address(new FakeXMetro(address(metro)));
        vault.setPayoutTokenAllowed(xMetro, false);
        vm.expectEmit(false, false, false, true);
        emit ICommissionVault.SwapExecutorSet(replacement, staking);
        vault.setSwapExecutor(replacement, staking);
        assertEq(vault.swapExecutor(), replacement);
        assertEq(vault.xMetro(), staking);
    }

    function test_setPayoutTokenAllowed_onlyOwner() public {
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.NotOwner.selector);
        vault.setPayoutTokenAllowed(xMetro, false);
    }

    function test_setSwapExecutor_cannotChangeHowAnEnabledTokenIsBought() public {
        address replacement = address(new FakeXMetro(address(metro)));
        vm.expectRevert(ICommissionVault.InvalidPayoutToken.selector);
        vault.setSwapExecutor(address(executor), replacement);
        vault.setPayoutTokenAllowed(xMetro, false);
        vault.setPayoutTokenAllowed(replacement, true);
        vm.expectRevert(ICommissionVault.InvalidPayoutToken.selector);
        vault.setSwapExecutor(address(executor), replacement);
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

    function test_recoveryFreezesPreferencesAndCarriesTheForcedToken() public {
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        vault.ownerSetPayoutAddress(CODE_A, affiliate3);
        vm.expectRevert(ICommissionVault.ChangePending.selector);
        _prefer(affiliate1, CODE_A, other);
        _convert(xMetro, _codes(), 0);
        assertEq(vault.totalClaimed(), 0);
        vm.warp(block.timestamp + vault.payoutTimelock());
        vault.activatePayoutChange(CODE_A);
        vm.expectRevert(ICommissionVault.WrongSender.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        _prefer(affiliate3, CODE_A, address(0));
        vm.prank(affiliate3);
        vm.expectRevert(ICommissionVault.PaidInToken.selector);
        vault.claim(CODE_A);
        _convert(xMetro, _codes(), 100e6);
        assertEq(xMetroToken.balanceOf(affiliate3), 100e18);
        assertEq(xMetroToken.balanceOf(affiliate1), 0);
    }

    function test_countsTrackNewBindingsAndActiveOverridesOnly() public {
        assertEq(vault.registeredCodeCount(), 3);
        vault.setPublicRegistrationEnabled(true);
        vm.prank(affiliate1);
        vault.registerCode("self");
        vm.prank(affiliate1);
        vault.changePayoutAddress("self", affiliate2);
        vault.ownerSetPayoutAddress("self", affiliate3);
        vm.warp(block.timestamp + vault.payoutTimelock());
        vault.activatePayoutChange("self");
        assertEq(vault.registeredCodeCount(), 4);

        vault.ownerSetPayoutToken("future", xMetro);
        vault.ownerSetPayoutToken("future", other);
        vault.setPayoutTokenAllowed(other, false);
        vault.ownerRegisterCode("future", affiliate2);
        assertEq(vault.registeredCodeCount(), 5);
        assertEq(vault.payoutTokenOverrideCount(), 1);
        vault.ownerSetPayoutToken("future", address(0));
        assertEq(vault.payoutTokenOverrideCount(), 0);
    }

    function testFuzz_conversionConservesSharesAndOtherReserves(uint256 extraA, uint256 extraB, uint256 sharePrice)
        public
    {
        extraA = bound(extraA, 0, 900e6);
        extraB = bound(extraB, 0, 940e6);
        sharePrice = bound(sharePrice, 1, 1e6);
        uint256 a = 100e6 + extraA;
        uint256 b = 60e6 + extraB;
        _settle(CODE_A, affiliate1, a);
        _settle(CODE_B, affiliate2, b);
        usdc.mint(address(vault), extraA + extraB);
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        _prefer(affiliate2, CODE_B, xMetro);
        xMetroToken.setMetroPerShare(sharePrice);
        (uint256 usdcIn,) = vault.previewConversion(_codes(), xMetro);
        assertEq(usdcIn, a + b);
        _convert(xMetro, _codes(), usdcIn);

        uint256 shares = (a + b) * 1e12 / sharePrice;
        uint256 shareA = xMetroToken.balanceOf(affiliate1);
        uint256 shareB = xMetroToken.balanceOf(affiliate2);
        assertEq(shareA + shareB, shares);
        if (a >= b) assertEq(shareB, shares * b / (a + b));
        else assertEq(shareA, shares * a / (a + b));
        assertEq(vault.totalClaimed(), a + b);
        assertEq(vault.requiredReserve(), 30e6);
        assertEq(usdc.balanceOf(address(vault)), 30e6);
        _assertVaultHoldsNoOutput();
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

    function test_delistedOverrideWaitsForOwnerInsteadOfPayingUsdc() public {
        _prefer(affiliate1, CODE_A, other);
        vault.ownerSetPayoutToken(CODE_A, xMetro);

        vault.setPayoutTokenAllowed(xMetro, false);
        assertEq(vault.payoutToken(CODE_A_HASH), xMetro);

        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.PaidInToken.selector);
        vault.claim(CODE_A);
        vault.ownerDistribute(_codes());
        vault.distributeEligible(_codes());
        assertEq(usdc.balanceOf(affiliate1), 0);
        vm.expectRevert(ICommissionVault.PayoutTokenNotAllowed.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        vm.expectRevert(ICommissionVault.PayoutTokenNotAllowed.selector);
        _convert(xMetro, _codes(), 160e6);
        assertEq(vault.getClaimable(CODE_A), 100e6);
        vault.ownerSetPayoutToken(CODE_A, address(0));
        assertEq(vault.payoutToken(CODE_A_HASH), other);
        _claimConverted(affiliate1, CODE_A, other, 100e6);
        assertEq(wbtc.balanceOf(affiliate1), 100e18);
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

    function test_usdc_keepsTransferThenClaimEventOrder() public {
        vm.recordLogs();
        vm.prank(affiliate1);
        vault.claim(CODE_A);
        vault.ownerDistribute(_codes());
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 7);
        for (uint256 i; i < 6; i += 2) {
            assertEq(logs[i].emitter, address(usdc));
            assertEq(logs[i].topics[0], keccak256("Transfer(address,address,uint256)"));
            assertEq(logs[i + 1].topics[0], ICommissionVault.CommissionClaimed.selector);
            assertEq(logs[i].topics[2], logs[i + 1].topics[2]);
        }
    }

    function test_convertEligible_duplicateCodesAndSamePayoutDoNotDoubleCount() public {
        _optInAll(xMetro);
        vm.prank(affiliate2);
        vault.changePayoutAddress(CODE_B, affiliate1);
        string[] memory codes = _codes();
        codes[2] = CODE_A;
        _convert(xMetro, codes, 160e6);
        assertEq(xMetroToken.balanceOf(affiliate1), 160e18);
        assertEq(vault.totalClaimed(), 160e6);
        assertEq(vault.requiredReserve(), 30e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_preservesPreexistingBalancesAndPendingReserve() public {
        _optInAll(xMetro);
        metro.mint(address(this), 10e18);
        metro.approve(xMetro, 10e18);
        xMetroToken.stake(10e18);
        xMetroToken.transfer(address(vault), 10e18);
        metro.mint(address(vault), 20e18);
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 110e6;
        amounts[1] = 75e6;
        amounts[2] = 30e6;
        vm.prank(operator);
        vault.proposeSettlement(_codes(), amounts);
        _convert(xMetro, _codes(), 160e6);
        assertEq(metro.balanceOf(address(vault)), 20e18);
        assertEq(xMetroToken.balanceOf(address(vault)), 10e18);
        assertEq(vault.requiredReserve(), 55e6);
        assertEq(vault.requiredTopUp(), 25e6);
        vm.warp(vault.pendingActivationTime());
        vault.activateSettlement();
        assertEq(vault.getClaimable(CODE_A), 10e6);
        assertEq(vault.getClaimable(CODE_B), 15e6);
        assertEq(vault.requiredReserve(), 55e6);
    }

    function test_claimConverted_rejectsShortRecipientTransfer() public {
        address taxed = address(new FeeToken(false));
        vault.setPayoutTokenAllowed(taxed, true);
        _prefer(affiliate1, CODE_A, taxed);
        vm.expectRevert(ICommissionVault.ConversionAccountingMismatch.selector);
        _claimConverted(affiliate1, CODE_A, taxed, 100e6);
        assertEq(vault.totalClaimed(), 0);
    }

    function test_convertEligible_cannotSpendExistingOutputOnTransferFees() public {
        FeeToken taxed = new FeeToken(true);
        taxed.mint(address(vault), 10);
        vault.setPayoutTokenAllowed(address(taxed), true);
        _prefer(affiliate1, CODE_A, address(taxed));
        vm.expectRevert(ICommissionVault.ConversionAccountingMismatch.selector);
        _convert(address(taxed), _codes(), 100e6);
        assertEq(taxed.balanceOf(address(vault)), 10);
        assertEq(taxed.balanceOf(affiliate1), 0);
        assertEq(vault.totalClaimed(), 0);
    }

    function test_convertEligible_smallPositiveSharesSettleAfterRounding() public {
        _settle("small", affiliate1, 0.5e6);
        _settle("large", affiliate2, 1.5e6);
        _prefer(affiliate1, "small", xMetro);
        _prefer(affiliate2, "large", xMetro);
        vault.setPayoutTokenMinAmount(xMetro, 0);
        executor.setOutPerIn(3);
        xMetroToken.setMetroPerShare(1e6);
        string[] memory codes = new string[](2);
        codes[0] = "small";
        codes[1] = "large";
        _convert(xMetro, codes, 2e6);
        assertEq(xMetroToken.balanceOf(affiliate1), 1);
        assertEq(xMetroToken.balanceOf(affiliate2), 5);
        assertEq(vault.totalClaimed(), 2e6);
        assertEq(vault.requiredReserve(), 190e6);
        _assertVaultHoldsNoOutput();
    }

    // ── convertEligible: xMETRO ─────────────────────────────

    function test_previewConversion_countsEachCodeOnceAndMatchesExecution() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vault.ownerSetPayoutToken(CODE_B, xMetro);
        _prefer(affiliate3, CODE_C, xMetro);
        string[] memory codes = new string[](5);
        codes[0] = CODE_A;
        codes[1] = CODE_C;
        codes[2] = CODE_A;
        codes[3] = CODE_B;
        codes[4] = "unknown";
        (uint256 usdcIn, bool[] memory eligible) = vault.previewConversion(codes, xMetro);
        assertEq(usdcIn, 160e6);
        assertEq(eligible.length, codes.length);
        assertTrue(eligible[0]);
        assertFalse(eligible[1]);
        assertFalse(eligible[2]);
        assertTrue(eligible[3]);
        assertFalse(eligible[4]);
        assertEq(vault.totalClaimed(), 0);

        _convert(xMetro, codes, usdcIn);
        assertEq(xMetroToken.balanceOf(affiliate1), 100e18);
        assertEq(xMetroToken.balanceOf(affiliate2), 60e18);
        (usdcIn, eligible) = vault.previewConversion(codes, xMetro);
        assertEq(usdcIn, 0);
        for (uint256 i; i < eligible.length; i++) {
            assertFalse(eligible[i]);
        }
    }

    function test_previewConversion_validatesTokenPageAndPause() public {
        vm.expectRevert(ICommissionVault.EmptyBatch.selector);
        vault.previewConversion(new string[](0), xMetro);
        string[] memory oversized = new string[](vault.MAX_BATCH_SIZE() + 1);
        vm.expectRevert(ICommissionVault.BatchTooLarge.selector);
        vault.previewConversion(oversized, xMetro);
        vm.expectRevert(ICommissionVault.ZeroPayoutToken.selector);
        vault.previewConversion(_codes(), address(0));
        vault.setPayoutTokenAllowed(xMetro, false);
        vm.expectRevert(ICommissionVault.PayoutTokenNotAllowed.selector);
        vault.previewConversion(_codes(), xMetro);
        vm.prank(guardian);
        vault.pause();
        vm.expectRevert(ICommissionVault.Paused.selector);
        vault.previewConversion(_codes(), other);
    }

    function test_previewConversion_skipsRecoveryButExistingWalletCanStillClaim() public {
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        vault.ownerSetPayoutAddress(CODE_A, affiliate3);
        (uint256 usdcIn, bool[] memory eligible) = vault.previewConversion(_codes(), xMetro);
        assertEq(usdcIn, 0);
        assertFalse(eligible[0]);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        assertEq(xMetroToken.balanceOf(affiliate1), 100e18);
        assertEq(xMetroToken.balanceOf(affiliate3), 0);
        assertEq(vault.requiredReserve(), 90e6);
    }

    function test_convertEligible_xMetro_paysXMetroProRata() public {
        _optInAll(xMetro);

        vm.expectEmit(true, true, false, true);
        emit ICommissionVault.CommissionClaimed(CODE_A_HASH, affiliate1, 100e6, 100e6);
        vm.expectEmit(true, true, false, true);
        emit ICommissionVault.CommissionClaimed(CODE_B_HASH, affiliate2, 60e6, 60e6);
        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.CommissionsConverted(xMetro, 2, 160e6, 160e18);
        _convert(xMetro, _codes(), 160e6);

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
        _convert(xMetro, _codes(), 160e6);

        uint256 shares = uint256(160e18) / 3;
        uint256 shareB = shares * 60e6 / 160e6;
        assertEq(xMetroToken.balanceOf(affiliate2), shareB);
        assertEq(xMetroToken.balanceOf(affiliate1), shares - shareB);
        assertGt(xMetroToken.balanceOf(affiliate1), shares * 100e6 / 160e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_zeroShareKeepsEveryClaim() public {
        _optInAll(xMetro);
        _settle("TINY", affiliate3, 1);
        _prefer(affiliate3, "TINY", xMetro);
        vault.setPayoutTokenMinAmount(xMetro, 0);
        string[] memory codes = _codes();
        codes[2] = "TINY";
        xMetroToken.setMetroPerShare(2e12);
        vm.expectRevert(ICommissionVault.ZeroAmount.selector);
        _convert(xMetro, codes, 160e6 + 1);
        assertEq(vault.totalClaimed(), 0);
        assertEq(vault.requiredReserve(), 190e6 + 1);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_zeroSharesKeepsClaim() public {
        _prefer(affiliate1, CODE_A, xMetro);
        xMetroToken.setMetroPerShare(100e18 + 1);
        vm.expectRevert(ICommissionVault.ZeroAmount.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        assertEq(vault.totalClaimed(), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_requoteAfterMoreCodesBecomeEligible() public {
        _optInAll(xMetro);
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.QuoteMismatch.selector);
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 160e18), "route");
        assertEq(vault.totalClaimed(), 0);
        assertEq(vault.requiredReserve(), 190e6);
    }

    function test_claimConverted_requoteAfterSettlement() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _settle(CODE_A, affiliate1, 120e6);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.QuoteMismatch.selector);
        vault.claimConverted(CODE_A, _quote(xMetro, 100e6, 100e18), "route");
        assertEq(vault.getClaimable(CODE_A), 120e6);
    }

    function test_claimConverted_requoteAfterOverride() public {
        _prefer(affiliate1, CODE_A, other);
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        vm.expectRevert(ICommissionVault.QuoteMismatch.selector);
        _claimConverted(affiliate1, CODE_A, other, 100e6);
        assertEq(vault.getClaimable(CODE_A), 100e6);
    }

    function test_convertEligible_mixedPayoutsUseQuotedMetroMinimum() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vault.ownerSetPayoutToken(CODE_B, xMetro);
        executor.setOutPerIn(5e11);
        xMetroToken.setMetroPerShare(2);

        vm.prank(operator);
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 80e18), "route");

        assertEq(xMetroToken.balanceOf(affiliate1), 25e18);
        assertEq(xMetroToken.balanceOf(affiliate2), 15e18);
        assertEq(vault.totalClaimed(), 160e6);
        assertEq(vault.requiredReserve(), 30e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_forcedPayoutEnforcesWalletQuote() public {
        vault.ownerSetPayoutToken(CODE_A, xMetro);
        executor.setOutPerIn(5e11);
        ICommissionVault.ConversionQuote memory quote = _quote(xMetro, 100e6, 50e18);

        executor.setDeliverShort(true);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.SlippageExceeded.selector);
        vault.claimConverted(CODE_A, quote, "route");
        assertEq(vault.getClaimable(CODE_A), 100e6);
        assertEq(usdc.balanceOf(address(vault)), 190e6);

        executor.setDeliverShort(false);
        vm.prank(affiliate1);
        vault.claimConverted(CODE_A, quote, "route");
        assertEq(xMetroToken.balanceOf(affiliate1), 50e18);
        assertEq(vault.getClaimable(CODE_A), 0);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_requiresNonzeroMinimum() public {
        _optInAll(xMetro);
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.ZeroAmount.selector);
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 0), "route");
        assertEq(vault.totalClaimed(), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
    }

    function test_claimConverted_requiresNonzeroMinimum() public {
        _prefer(affiliate1, CODE_A, other);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.ZeroAmount.selector);
        vault.claimConverted(CODE_A, _quote(other, 100e6, 0), "route");
        assertEq(vault.totalClaimed(), 0);
    }

    function test_claimConverted_vaultChecksExpiry() public {
        _prefer(affiliate1, CODE_A, other);
        vm.prank(affiliate1);
        vm.expectRevert(ICommissionVault.QuoteExpired.selector);
        vault.claimConverted(CODE_A, ICommissionVault.ConversionQuote(other, 100e6, 1, block.timestamp), "route");
        assertEq(vault.totalClaimed(), 0);
    }

    function test_setPayoutTokenAllowed_rejectsUsdcAndNonContracts() public {
        vm.expectRevert(ICommissionVault.InvalidPayoutToken.selector);
        vault.setPayoutTokenAllowed(address(usdc), true);
        vm.expectRevert(ICommissionVault.InvalidPayoutToken.selector);
        vault.setPayoutTokenAllowed(affiliate1, true);
    }

    function test_setSwapExecutor_rejectsNonContractAndInvalidStakingToken() public {
        vm.expectRevert(ICommissionVault.InvalidSwapExecutor.selector);
        vault.setSwapExecutor(affiliate1, xMetro);
        FakeXMetro wrongAsset = new FakeXMetro(address(usdc));
        vm.expectRevert(ICommissionVault.InvalidPayoutToken.selector);
        vault.setSwapExecutor(address(executor), address(wrongAsset));
    }

    function test_convertEligible_skipsIneligibleCodes() public {
        _optInAll(xMetro);
        _prefer(affiliate2, CODE_B, other);
        _settle("UNBOUND_PENDING", affiliate3, 80e6);
        vault.ownerSetPayoutToken("UNBOUND", xMetro);
        vault.ownerSetPayoutToken("UNBOUND_PENDING", xMetro);
        vault.ownerSetPayoutAddress("UNBOUND_PENDING", affiliate2);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);

        _settle("VAULT", address(vault), 80e6);
        vault.ownerSetPayoutToken("VAULT", xMetro);
        string[] memory codes = new string[](6);
        codes[0] = CODE_A;
        codes[1] = CODE_B;
        codes[2] = CODE_C;
        codes[3] = "UNBOUND";
        codes[4] = "UNBOUND_PENDING";
        codes[5] = "VAULT";
        (uint256 usdcIn, bool[] memory eligible) = vault.previewConversion(codes, xMetro);
        assertEq(usdcIn, 0);
        for (uint256 i; i < eligible.length; i++) {
            assertFalse(eligible[i]);
        }
        _convert(xMetro, codes, usdcIn);

        assertEq(usdc.balanceOf(address(executor)), 100e6);
        assertEq(vault.totalClaimed(), 100e6);
    }

    function test_convertEligible_onlyMatchingCodesConverted() public {
        _prefer(affiliate2, CODE_B, xMetro);
        _convert(xMetro, _codes(), 60e6);
        assertEq(xMetroToken.balanceOf(affiliate2), 60e18);
        assertEq(usdc.balanceOf(address(executor)), 60e6);
        assertEq(vault.claimed(CODE_A_HASH), 0);
        assertEq(vault.totalClaimed(), 60e6);
    }

    function test_convertEligible_allSkipped_noSwap() public {
        vault.setSwapExecutor(address(0), xMetro);
        _convert(xMetro, _codes(), 0);
        assertEq(vault.totalClaimed(), 0);
    }

    // ── convertEligible: reverts ────────────────────────────

    function test_convertEligible_emptyBatch() public {
        vm.expectRevert(ICommissionVault.EmptyBatch.selector);
        _convert(xMetro, new string[](0), 0);
    }

    function test_convertEligible_batchTooLarge() public {
        string[] memory codes = new string[](vault.MAX_BATCH_SIZE() + 1);
        vm.expectRevert(ICommissionVault.BatchTooLarge.selector);
        _convert(xMetro, codes, 0);
    }

    function test_convertEligible_zeroToken() public {
        vm.expectRevert(ICommissionVault.ZeroPayoutToken.selector);
        _convert(address(0), _codes(), 0);
    }

    function test_convertEligible_onlyOperator() public {
        vm.expectRevert(ICommissionVault.NotOperator.selector);
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 1), "route");
    }

    function test_convertEligible_paused() public {
        vm.prank(guardian);
        vault.pause();
        vm.expectRevert(ICommissionVault.Paused.selector);
        _convert(xMetro, _codes(), 160e6);
    }

    function test_convertEligible_noSwapExecutor() public {
        _optInAll(xMetro);
        vault.setSwapExecutor(address(0), xMetro);
        vm.expectRevert(ICommissionVault.NoSwapExecutor.selector);
        _convert(xMetro, _codes(), 160e6);
    }

    function test_convertEligible_underfunded() public {
        _optInAll(xMetro);
        vm.prank(address(vault));
        usdc.transfer(owner, 100e6);
        vm.expectRevert();
        _convert(xMetro, _codes(), 160e6);
    }

    function test_convertEligible_executorSlippageRevertRollsBackAccounting() public {
        _optInAll(xMetro);
        vm.prank(operator);
        vm.expectRevert("Slippage");
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 160e18 + 1), "route");
        assertEq(vault.totalClaimed(), 0);
        assertEq(vault.claimed(CODE_A_HASH), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
    }

    function test_convertEligible_vaultChecksItsOwnGain() public {
        _optInAll(xMetro);
        executor.setDeliverShort(true);
        vm.prank(operator);
        vm.expectRevert(ICommissionVault.SlippageExceeded.selector);
        vault.convertEligible(_codes(), _quote(xMetro, 160e6, 160e18), "route");
    }

    function test_convertEligible_rejectsPartialSpendByReplacement() public {
        _optInAll(xMetro);
        executor.setUnderspend(true);
        vm.expectRevert(ICommissionVault.ConversionAccountingMismatch.selector);
        _convert(xMetro, _codes(), 160e6);
        assertEq(vault.totalClaimed(), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_rejectsPartialStake() public {
        _prefer(affiliate1, CODE_A, xMetro);
        xMetroToken.setShortStake(true);
        vm.expectRevert(ICommissionVault.ConversionAccountingMismatch.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        assertEq(vault.totalClaimed(), 0);
        assertEq(usdc.balanceOf(address(vault)), 190e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_xMetroPaused() public {
        _optInAll(xMetro);
        xMetroToken.setPaused(true);
        vm.expectRevert("xMETRO paused");
        _convert(xMetro, _codes(), 160e6);
    }

    function test_convertEligible_reentrancyRejected() public {
        _optInAll(xMetro);
        _reenterFromExecutor();
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _convert(xMetro, _codes(), 160e6);
    }

    // ── convertEligible: other whitelisted token ────────────

    function test_convertEligible_otherToken_paysTokenProRata() public {
        _optInAll(other);
        executor.setOutPerIn(3);

        vm.expectEmit(true, false, false, true);
        emit ICommissionVault.CommissionsConverted(other, 2, 160e6, 480e6);
        _convert(other, _codes(), 160e6);

        assertEq(wbtc.balanceOf(affiliate1), 300e6);
        assertEq(wbtc.balanceOf(affiliate2), 180e6);
        assertEq(vault.totalClaimed(), 160e6);
        _assertVaultHoldsNoOutput();
    }

    function test_convertEligible_lowerTokenMinimumPaysCodeBelowUsdcMinimum() public {
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        _optInAll(xMetro);
        _convert(xMetro, _codes(), 190e6);

        assertEq(vault.totalClaimed(), 190e6);
        assertEq(xMetroToken.balanceOf(affiliate3), 30e18);
    }

    function test_convertEligible_higherTokenMinimumSkipsCodeAboveUsdcMinimum() public {
        vault.setPayoutTokenMinAmount(other, 80e6);
        _optInAll(other);
        _convert(other, _codes(), 100e6);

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
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);

        assertEq(xMetroToken.balanceOf(affiliate1), 100e18);
        assertEq(vault.totalClaimed(), 100e6);
        assertEq(vault.claimed(CODE_A_HASH), 100e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_otherToken() public {
        vault.ownerSetPayoutToken(CODE_A, other);
        _claimConverted(affiliate1, CODE_A, other, 100e6);
        assertEq(wbtc.balanceOf(affiliate1), 100e18);
        assertEq(vault.totalClaimed(), 100e6);
        _assertVaultHoldsNoOutput();
    }

    function test_claimConverted_wrongSender() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.expectRevert(ICommissionVault.WrongSender.selector);
        _claimConverted(affiliate2, CODE_A, xMetro, 100e6);
    }

    function test_claimConverted_usdcCode() public {
        vm.expectRevert(ICommissionVault.PaidInUsdc.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
    }

    function test_claimConverted_nothingOwed() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
        vm.expectRevert(ICommissionVault.NothingToClaim.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
    }

    function test_claimConverted_belowMinimum() public {
        _prefer(affiliate3, CODE_C, xMetro);
        vm.expectRevert(ICommissionVault.BelowMinimumClaim.selector);
        _claimConverted(affiliate3, CODE_C, xMetro, 30e6);
    }

    function test_claimConverted_usesTokenMinimum() public {
        vault.setPayoutTokenMinAmount(xMetro, 25e6);
        _prefer(affiliate3, CODE_C, xMetro);
        _claimConverted(affiliate3, CODE_C, xMetro, 30e6);
        assertEq(xMetroToken.balanceOf(affiliate3), 30e18);

        vault.setPayoutTokenMinAmount(other, 80e6);
        _prefer(affiliate2, CODE_B, other);
        vm.expectRevert(ICommissionVault.BelowMinimumClaim.selector);
        _claimConverted(affiliate2, CODE_B, other, 60e6);
    }

    function test_claimConverted_slippage() public {
        _prefer(affiliate1, CODE_A, xMetro);
        vm.prank(affiliate1);
        vm.expectRevert("Slippage");
        vault.claimConverted(CODE_A, _quote(xMetro, 100e6, 100e18 + 1), "route");
    }

    function test_claimConverted_reentrancyRejected() public {
        _prefer(affiliate1, CODE_A, xMetro);
        _reenterFromExecutor();
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        _claimConverted(affiliate1, CODE_A, xMetro, 100e6);
    }

    function _reenterFromExecutor() private {
        executor.setReenter(
            address(vault), abi.encodeCall(vault.claimConverted, (CODE_A, _quote(xMetro, 100e6, 1), ""))
        );
    }
}
