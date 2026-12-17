// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {CommissionVault} from "@metro/commission/CommissionVault.sol";
import {ICommissionVault} from "@metro/commission/interfaces/ICommissionVault.sol";
import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";
import {MetroDistributorBase} from "../../../src/MetroDistributorBase.sol";
import {MetroDistributorV1} from "../../../src/MetroDistributorV1.sol";
import {MainnetForkBase, IUniswapV2RouterMainnet} from "./MainnetForkBase.sol";

contract CommissionPayoutMainnetTest is MainnetForkBase {
    address private affiliate = makeAddr("affiliate");
    address private partner = makeAddr("partner");
    SwapExecutor private executor;

    function setUp() public {
        _fork();
        _deploySystem();
        core.unpause();
        _createMetroPool(10_000 ether, 10_000e6);
        executor = SwapExecutor(
            deployCode("SwapExecutor.sol:SwapExecutor", abi.encode(address(this), V2_ROUTER, ONEINCH_ROUTER))
        );
        _configure(vault);
        vault.ownerRegisterCode("opt-in", affiliate);
        vault.ownerRegisterCode("forced", partner);
        vm.prank(affiliate);
        vault.setPayoutToken("opt-in", address(core));
        vault.ownerSetPayoutToken("forced", address(core));
        _settle(vault, 100e6);
        _fundUSDC(address(vault), 160e6);
    }

    function _configure(CommissionVault target) private {
        executor.setCaller(address(target), true);
        target.setSwapExecutor(address(executor), address(core));
        target.setPayoutTokenAllowed(address(core), true);
    }

    function _codes() private pure returns (string[] memory codes) {
        codes = new string[](2);
        codes[0] = "opt-in";
        codes[1] = "forced";
    }

    function _settle(CommissionVault target, uint256 cumulative) private {
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = cumulative;
        amounts[1] = 60e6;
        target.proposeSettlement(_codes(), amounts);
        vm.warp(target.pendingActivationTime());
        target.activateSettlement();
    }

    function _quote(uint256 usdcIn) private view returns (ICommissionVault.ConversionQuote memory) {
        address[] memory path = new address[](2);
        path[0] = USDC;
        path[1] = address(metro);
        uint256 out = IUniswapV2RouterMainnet(V2_ROUTER).getAmountsOut(usdcIn, path)[1];
        return ICommissionVault.ConversionQuote(address(core), usdcIn, out, vm.getBlockTimestamp() + 300);
    }

    function _assertClean(CommissionVault target) private view {
        assertEq(metro.balanceOf(address(target)), 0);
        assertEq(core.balanceOf(address(target)), 0);
        assertEq(metro.allowance(address(target), address(core)), 0);
        assertEq(IERC20(USDC).allowance(address(target), address(executor)), 0);
        assertEq(IERC20(USDC).allowance(address(executor), V2_ROUTER), 0);
        assertEq(IERC20(USDC).balanceOf(address(executor)), 0);
        assertEq(metro.balanceOf(address(executor)), 0);
    }

    function test_v2SelfClaimThenVaultReplacementAndNextBatch() public {
        bytes memory route = SwapData.v2(USDC, address(metro));
        ICommissionVault.ConversionQuote memory first = _quote(100e6);
        vm.prank(affiliate);
        vault.claimConverted("opt-in", first, route);
        assertEq(core.balanceOf(affiliate), first.minAmountOut);
        assertEq(vault.requiredReserve(), 60e6);
        _assertClean(vault);

        vault.pause();
        executor.setCaller(address(vault), false);
        MetroDistributorV1 nextDistributor = MetroDistributorV1(
            deployCode(
                "MetroDistributorV1.sol:MetroDistributorV1",
                abi.encode(address(core), makeAddr("treasury"), makeAddr("pol"), address(this))
            )
        );
        CommissionVault next = new CommissionVault(
            USDC, address(nextDistributor), address(this), address(this), 1_000e6, 10_000e6, true, 1 days, 1 days
        );
        _configure(next);
        vm.expectRevert(MetroDistributorBase.CommissionVaultMigrationPending.selector);
        nextDistributor.setCommissionVault(address(next));
        bytes32[] memory hashes = new bytes32[](2);
        hashes[0] = keccak256("opt-in");
        hashes[1] = keccak256("forced");
        next.seedFromVault(vault, hashes);
        vault.rescueToken(USDC, address(next), IERC20(USDC).balanceOf(address(vault)));
        next.finalizeMigration();
        assertEq(next.getClaimable("opt-in"), 0);
        assertEq(next.getClaimable("forced"), 60e6);
        vm.prank(partner);
        vm.expectRevert(ICommissionVault.PaidInToken.selector);
        next.claim("forced");

        core.setRewardDistributor(address(nextDistributor));
        nextDistributor.setCommissionVault(address(next));
        nextDistributor.setMaxCommissionSplitBps(2_000);
        nextDistributor.setOperator(address(this), true);
        _settle(next, 120e6);
        assertEq(next.requiredTopUp(), 20e6);
        _fundUSDC(address(nextDistributor), 100e6);
        nextDistributor.distribute(0);
        assertEq(next.requiredTopUp(), 0);
        uint256 earned = core.claimable(affiliate);
        assertApproxEqAbs(earned, 40e6, 1);

        (uint256 usdcIn, bool[] memory eligible) = next.previewConversion(_codes(), address(core));
        assertEq(usdcIn, 80e6);
        assertTrue(eligible[0] && eligible[1]);
        ICommissionVault.ConversionQuote memory second = _quote(usdcIn);
        next.convertEligible(_codes(), second, route);
        uint256 optInShares = second.minAmountOut / 4;
        assertEq(core.balanceOf(affiliate), first.minAmountOut + optInShares);
        assertEq(core.balanceOf(partner), second.minAmountOut - optInShares);
        assertEq(core.claimable(affiliate), earned);
        assertEq(core.claimable(partner), 0);
        assertEq(core.claimable(address(next)), 0);
        assertEq(next.totalClaimed(), 180e6);
        assertEq(next.requiredReserve(), 0);
        assertEq(IERC20(USDC).balanceOf(address(next)), 0);
        assertEq(IERC20(USDC).balanceOf(address(vault)), 0);
        _assertClean(next);
        _fundUSDC(address(nextDistributor), 100e6);
        nextDistributor.distribute(0);
        assertGt(core.claimable(partner), 0);
        assertGt(core.claimable(affiliate), earned);
    }

    function test_v2RejectsStaleQuoteBeforeSpendingUSDC() public {
        (uint256 usdcIn,) = vault.previewConversion(_codes(), address(core));
        assertEq(usdcIn, 160e6);
        ICommissionVault.ConversionQuote memory stale = _quote(usdcIn);
        _settle(vault, 120e6);
        _fundUSDC(address(vault), 20e6);
        bytes memory route = SwapData.v2(USDC, address(metro));
        vm.expectRevert(ICommissionVault.QuoteMismatch.selector);
        vault.convertEligible(_codes(), stale, route);
        assertEq(vault.totalClaimed(), 0);
        assertEq(vault.requiredReserve(), 180e6);
        assertEq(IERC20(USDC).balanceOf(address(vault)), 180e6);
        _assertClean(vault);
    }

    function test_replacedExecutorOneInchDirectPayout() public {
        // The recorded 1inch route binds its receiver, so put the replacement executor at that address on this fork.
        string memory fixture = vm.readFile(
            "integration/testing/ethereum-fork/evidence/2026-09-29-eth26077998-01/oneinch-gas-proxy-five-routes.json"
        );
        address receiver = vm.parseJsonAddress(fixture, ".proxy");
        assertEq(vm.parseJsonAddress(fixture, ".routes[1].tokenOut"), WBTC);
        bytes memory route = SwapData.oneInch(vm.parseJsonBytes(fixture, ".routes[1].calldata"));
        deployCodeTo("SwapExecutor.sol:SwapExecutor", abi.encode(address(this), V2_ROUTER, ONEINCH_ROUTER), receiver);
        executor.setCaller(address(vault), false);
        executor = SwapExecutor(receiver);
        _configure(vault);
        vault.setPayoutTokenAllowed(WBTC, true);
        vm.prank(affiliate);
        vault.setPayoutToken("opt-in", WBTC);
        vault.convertEligible(
            _codes(), ICommissionVault.ConversionQuote(WBTC, 100e6, 100_000, block.timestamp + 300), route
        );
        assertGe(IERC20(WBTC).balanceOf(affiliate), 100_000);
        assertEq(IERC20(WBTC).balanceOf(receiver), 0);
        assertEq(IERC20(WBTC).balanceOf(address(vault)), 0);
        assertEq(IERC20(USDC).allowance(receiver, ONEINCH_ROUTER), 0);
        assertEq(vault.requiredReserve(), 60e6);
        _assertClean(vault);
    }
}
