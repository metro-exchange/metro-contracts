// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MetroDistributorBase} from "../../../src/MetroDistributorBase.sol";
import {MetroDistributorV1} from "../../../src/MetroDistributorV1.sol";
import {MetroDistributorV2} from "../../../src/MetroDistributorV2.sol";
import {IOneInchAggregationRouterV6, SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";
import {MainnetForkBase} from "./MainnetForkBase.sol";

contract WbtcAsMetroXMetro {
    IERC20 public immutable rewardToken;
    IERC20 public immutable METRO;

    constructor(address rewardToken_, address metro_) {
        rewardToken = IERC20(rewardToken_);
        METRO = IERC20(metro_);
    }

    function depositRewards(uint256 amount) external {
        require(rewardToken.transferFrom(msg.sender, address(this), amount), "pull failed");
    }
}

contract DistributorBuybackMainnetTest is MainnetForkBase {
    string private constant FIXTURE =
        "integration/testing/ethereum-fork/evidence/2026-09-29-eth26077998-01/oneinch-gas-proxy-five-routes.json";
    address private constant RECEIVER = 0x2169b1ec8eF2B10FBcE8ca50d064B6F64D3dfDb0;
    address private constant UNISWAP_V4_POOL_MANAGER = 0x000000000004444c5dc75cB358380D2e3dE08A90;
    bytes4 private constant POOL_MANAGER_UNLOCK = 0x48c89491;
    uint256 private constant WBTC_ROUTE = 1;
    uint256 private constant AMOUNT_IN = 100e6;

    address private operator = makeAddr("operator");
    address private treasury = makeAddr("treasury");
    address private polVault = makeAddr("polVault");
    WbtcAsMetroXMetro private xMetroStub;

    function setUp() public {
        _fork();
        assertEq(vm.parseJsonAddress(vm.readFile(FIXTURE), ".proxy"), RECEIVER);
        assertEq(vm.parseJsonUint(vm.readFile(FIXTURE), ".amountIn"), AMOUNT_IN);
        xMetroStub = new WbtcAsMetroXMetro(USDC, WBTC);
    }

    function _wbtcRoute() private view returns (bytes memory) {
        string memory route = string.concat(".routes[", vm.toString(WBTC_ROUTE), "]");
        assertEq(vm.parseJsonAddress(vm.readFile(FIXTURE), string.concat(route, ".tokenOut")), WBTC);
        return vm.parseJsonBytes(vm.readFile(FIXTURE), string.concat(route, ".calldata"));
    }

    function _minReturn() private view returns (uint256) {
        (, IOneInchAggregationRouterV6.SwapDescription memory desc,) = abi.decode(
            this.withoutSelector(_wbtcRoute()), (address, IOneInchAggregationRouterV6.SwapDescription, bytes)
        );
        return desc.minReturnAmount;
    }

    function _swapData() private view returns (bytes memory) {
        return SwapData.oneInch(_wbtcRoute(), AMOUNT_IN);
    }

    function withoutSelector(bytes calldata call) external pure returns (bytes memory) {
        return call[4:];
    }

    function _deploy(string memory artifact, bytes memory constructorArgs)
        private
        returns (MetroDistributorBase distributor)
    {
        distributor = MetroDistributorBase(deployCode(artifact, constructorArgs));
        deployCodeTo("SwapExecutor.sol:SwapExecutor", abi.encode(address(this), V2_ROUTER, ONEINCH_ROUTER), RECEIVER);
        SwapExecutor(RECEIVER).setCaller(address(distributor), true);
        distributor.setSwapExecutor(RECEIVER);
        distributor.setOperator(operator, true);
        vm.prank(USDC_HOLDER);
        IERC20(USDC).transfer(address(distributor), 1_000e6);
        vm.prank(operator);
        distributor.distribute(0);
    }

    function _deployV1() private returns (MetroDistributorBase) {
        return _deploy(
            "MetroDistributorV1.sol:MetroDistributorV1",
            abi.encode(address(xMetroStub), treasury, polVault, address(this))
        );
    }

    function _deployV2() private returns (MetroDistributorBase) {
        return
            _deploy(
                "MetroDistributorV2.sol:MetroDistributorV2", abi.encode(address(xMetroStub), treasury, address(this))
            );
    }

    function _buybackThroughOneInch(MetroDistributorBase distributor, address recipient) private {
        uint256 pendingBefore = distributor.pendingBuyback();
        uint256 recipientBefore = IERC20(WBTC).balanceOf(recipient);
        uint256 minReturn = _minReturn();

        vm.expectCall(UNISWAP_V4_POOL_MANAGER, abi.encodeWithSelector(POOL_MANAGER_UNLOCK));
        vm.expectEmit(true, false, false, false, address(distributor));
        emit MetroDistributorBase.BuybackExecuted(recipient, AMOUNT_IN, 0);
        vm.prank(operator);
        uint256 metroOut = distributor.buyback(AMOUNT_IN, minReturn, block.timestamp + 300, _swapData());

        assertGe(metroOut, minReturn);
        assertEq(IERC20(WBTC).balanceOf(recipient) - recipientBefore, metroOut);
        assertEq(IERC20(WBTC).balanceOf(address(distributor)), 0);
        assertEq(IERC20(WBTC).balanceOf(RECEIVER), 0);
        assertEq(distributor.pendingBuyback(), pendingBefore - AMOUNT_IN);
        assertEq(IERC20(USDC).balanceOf(address(distributor)), pendingBefore - AMOUNT_IN);
        assertEq(IERC20(USDC).balanceOf(RECEIVER), 0);
        assertEq(IERC20(USDC).allowance(address(distributor), RECEIVER), 0);
        assertEq(IERC20(USDC).allowance(RECEIVER, ONEINCH_ROUTER), 0);
    }

    function test_V1BuysBackThroughRealOneInchAndFundsPolVault() public {
        MetroDistributorBase distributor = _deployV1();
        assertEq(distributor.pendingBuyback(), AMOUNT_IN);
        assertEq(IERC20(USDC).balanceOf(polVault), 150e6);
        _buybackThroughOneInch(distributor, polVault);
    }

    function test_V2BuysBackThroughRealOneInchAndSendsToBurnAddress() public {
        MetroDistributorBase distributor = _deployV2();
        assertEq(distributor.pendingBuyback(), 2 * AMOUNT_IN);
        _buybackThroughOneInch(distributor, MetroDistributorV2(address(distributor)).burnAddress());
    }

    function test_MinOutAboveCalldataMinReturnRevertsWithStateUnchanged() public {
        MetroDistributorBase distributor = _deployV1();
        bytes memory swapData = _swapData();
        uint256 minReturn = _minReturn();
        vm.prank(operator);
        vm.expectRevert(SwapExecutor.InvalidSwapRequest.selector);
        distributor.buyback(AMOUNT_IN, minReturn + 1, block.timestamp + 300, swapData);
        assertEq(distributor.pendingBuyback(), AMOUNT_IN);
        assertEq(IERC20(USDC).balanceOf(address(distributor)), AMOUNT_IN);
        assertEq(IERC20(WBTC).balanceOf(polVault), 0);
    }
}
