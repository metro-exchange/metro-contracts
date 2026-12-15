// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Test} from "forge-std/Test.sol";

import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";
import {MockUniswapV2Router} from "@metro/swap/test/mocks/MockUniswapV2Router.sol";
import {xMETRO} from "../../src/xMETRO.sol";
import {ICommissionVault} from "../fork-v2/mainnet/vendor/interfaces/ICommissionVault.sol";
import {CommissionVault} from "../fork-v2/mainnet/vendor/CommissionVault.sol";
import {CoreFlowToken} from "./XMetroCore.adapter.t.sol";

/// @notice CommissionVault payouts through the real SwapExecutor into the real xMETRO.
contract CommissionVaultConversionIntegrationTest is Test {
    CoreFlowToken metro;
    CoreFlowToken usdc;
    CoreFlowToken output;
    xMETRO core;
    CommissionVault vault;
    SwapExecutor executor;
    MockUniswapV2Router router;

    address operator = makeAddr("operator");
    address affiliate1 = makeAddr("affiliate1");
    address affiliate2 = makeAddr("affiliate2");

    function setUp() public {
        metro = new CoreFlowToken("Metro", "METRO", 18);
        usdc = new CoreFlowToken("USD Coin", "USDC", 6);
        output = new CoreFlowToken("Output", "OUT", 18);
        core = xMETRO(
            _create(
                abi.encodePacked(
                    vm.getCode("xMETRO.sol:xMETRO"),
                    abi.encode(address(this), address(metro), address(usdc), makeAddr("forfeiture"), 20_000)
                )
            )
        );
        vault = new CommissionVault(
            address(usdc), makeAddr("distributor"), operator, makeAddr("guardian"), 1e12, 1e13, false, 1 hours, 1 hours
        );

        router = new MockUniswapV2Router();
        metro.mint(address(router), 1e30);
        output.mint(address(router), 1e30);
        executor = new SwapExecutor(address(this), address(router), address(0));
        executor.setCaller(address(vault), true);

        vault.setSwapExecutor(address(executor), address(core));
        vault.setPayoutTokenAllowed(address(core), true);
        vault.setPayoutTokenAllowed(address(output), true);
        vault.setPayoutTokenMinRate(address(core), 1e18);
        vault.setPayoutTokenMinRate(address(output), 1e18);

        _settle(affiliate1, affiliate2, 100e6, 60e6);
        usdc.mint(address(vault), 160e6);
    }

    function test_convertEligible_xMetro_paysXMetro() public {
        _optIn(address(core));
        vm.prank(operator);
        vault.convertEligible(_codes(), _quote(address(core), 160e6, 160e18), _route(address(metro)));

        assertEq(core.balanceOf(affiliate1), 100e18);
        assertEq(core.balanceOf(affiliate2), 60e18);
        assertEq(metro.balanceOf(address(core)), 160e18);
        assertEq(vault.totalClaimed(), 160e6);
        _assertNothingLeftBehind();
    }

    function test_convertEligible_otherToken_paysToken() public {
        _optIn(address(output));
        vm.prank(operator);
        vault.convertEligible(_codes(), _quote(address(output), 160e6, 160e18), _route(address(output)));

        assertEq(output.balanceOf(affiliate1), 100e18);
        assertEq(output.balanceOf(affiliate2), 60e18);
        assertEq(vault.totalClaimed(), 160e6);
        _assertNothingLeftBehind();
    }

    function test_claimConverted_xMetro() public {
        _optIn(address(core));
        vm.prank(affiliate1);
        vault.claimConverted("CODE_A", _quote(address(core), 100e6, 100e18), _route(address(metro)));

        assertEq(core.balanceOf(affiliate1), 100e18);
        assertEq(vault.totalClaimed(), 100e6);
        assertEq(usdc.balanceOf(address(vault)), 60e6);
        _assertNothingLeftBehind();
    }

    function test_ownerOverride_forcesXMetroPayout() public {
        vault.ownerSetPayoutToken("CODE_A", address(core));

        vm.prank(affiliate1);
        vm.expectRevert(bytes4(keccak256("PaidInToken()")));
        vault.claim("CODE_A");

        vm.prank(operator);
        vault.convertEligible(_codes(), _quote(address(core), 100e6, 100e18), _route(address(metro)));
        assertEq(core.balanceOf(affiliate1), 100e18);
        assertEq(core.balanceOf(affiliate2), 0);

        vm.prank(affiliate2);
        vault.claim("CODE_B");
        assertEq(usdc.balanceOf(affiliate2), 60e6);
    }

    function test_slippageRevertsAndKeepsEntitlement() public {
        _optIn(address(core));
        bytes memory route = _route(address(metro));
        vm.prank(operator);
        vm.expectRevert(SwapExecutor.SlippageExceeded.selector);
        vault.convertEligible(_codes(), _quote(address(core), 160e6, 160e18 + 1), route);
        assertEq(vault.totalClaimed(), 0);
    }

    function test_routeToWrongTokenReverts() public {
        _optIn(address(core));
        bytes memory route = _route(address(output));
        vm.prank(operator);
        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        vault.convertEligible(_codes(), _quote(address(core), 160e6, 1), route);
    }

    function test_vaultMustBeWhitelistedOnExecutor() public {
        _optIn(address(core));
        executor.setCaller(address(vault), false);
        bytes memory route = _route(address(metro));
        vm.prank(operator);
        vm.expectRevert(SwapExecutor.UnauthorizedCaller.selector);
        vault.convertEligible(_codes(), _quote(address(core), 160e6, 1), route);
    }

    function test_replacedExecutorServesTheVault() public {
        _optIn(address(core));
        SwapExecutor replacement = new SwapExecutor(address(this), address(router), address(0));
        replacement.setCaller(address(vault), true);
        vault.setSwapExecutor(address(replacement), address(core));

        vm.prank(operator);
        vault.convertEligible(_codes(), _quote(address(core), 160e6, 160e18), _route(address(metro)));
        assertEq(core.balanceOf(affiliate1), 100e18);
        assertEq(core.balanceOf(affiliate2), 60e18);
    }

    function _settle(address payout1, address payout2, uint256 amount1, uint256 amount2) private {
        vault.ownerRegisterCode("CODE_A", payout1);
        vault.ownerRegisterCode("CODE_B", payout2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amount1;
        amounts[1] = amount2;
        vm.prank(operator);
        vault.proposeSettlement(_codes(), amounts);
        vm.warp(block.timestamp + vault.settlementTimelock());
        vault.activateSettlement();
    }

    function _codes() private pure returns (string[] memory codes) {
        codes = new string[](2);
        codes[0] = "CODE_A";
        codes[1] = "CODE_B";
    }

    function _optIn(address token) private {
        vm.prank(affiliate1);
        vault.setPayoutToken("CODE_A", token);
        vm.prank(affiliate2);
        vault.setPayoutToken("CODE_B", token);
    }

    function _quote(address token, uint256 usdcIn, uint256 minimum)
        private
        view
        returns (ICommissionVault.ConversionQuote memory)
    {
        return ICommissionVault.ConversionQuote(token, usdcIn, minimum, block.timestamp + 1);
    }

    function _route(address tokenOut) private view returns (bytes memory) {
        return SwapData.v2(address(usdc), tokenOut);
    }

    function _assertNothingLeftBehind() private view {
        assertEq(metro.balanceOf(address(vault)), 0);
        assertEq(core.balanceOf(address(vault)), 0);
        assertEq(output.balanceOf(address(vault)), 0);
        assertEq(metro.allowance(address(vault), address(core)), 0);
        assertEq(usdc.allowance(address(vault), address(executor)), 0);
        assertEq(usdc.balanceOf(address(executor)), 0);
        assertEq(metro.balanceOf(address(executor)), 0);
    }

    function _create(bytes memory initCode) private returns (address deployed) {
        assembly ("memory-safe") {
            deployed := create(0, add(initCode, 32), mload(initCode))
        }
    }
}
