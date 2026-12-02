// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Test.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MetroDistributorBase} from "../../src/MetroDistributorBase.sol";
import {MetroDistributorV1} from "../../src/MetroDistributorV1.sol";
import {MetroDistributorV2} from "../../src/MetroDistributorV2.sol";
import {xMETRO} from "../../src/xMETRO.sol";
import {MetroDistributorFixture} from "../mocks/MetroDistributorFixture.sol";
import {MockOneInchExecutor, MockOneInchRouter} from "../mocks/MockOneInchRouter.sol";
import {MockUniswapV2Router} from "../mocks/MockUniswapV2Router.sol";

abstract contract MetroDistributorBuybackTest is MetroDistributorFixture {
    bytes32 internal constant DOMAIN = keccak256("XMETRO_SWAP_V2");
    uint256 internal constant GROSS = 1_000e6;
    uint256 internal constant DEADLINE_OFFSET = 300;

    xMETRO internal xmetro;
    MetroDistributorBase internal distributor;
    MockUniswapV2Router internal routerV2;
    MockOneInchRouter internal oneInch;
    address internal executor;

    address internal operator = makeAddr("operator");
    address internal outsider = makeAddr("outsider");
    address internal treasury = makeAddr("treasury");

    function _deployDistributor() internal virtual returns (MetroDistributorBase);
    function _recipient() internal view virtual returns (address);
    function _setRecipient(address recipient) internal virtual;
    function _expectedPending(uint256 gross) internal pure virtual returns (uint256);

    function setUp() public {
        _deployTokens();
        xmetro = _deployCoreWithStaker(100 ether);
        distributor = _deployDistributor();
        xmetro.setRewardDistributor(address(distributor));
        distributor.setOperator(operator, true);

        routerV2 = new MockUniswapV2Router();
        oneInch = new MockOneInchRouter();
        executor = address(new MockOneInchExecutor());
        distributor.setRouters(address(routerV2), address(oneInch));
        metro.mint(address(routerV2), 1_000_000 ether);
        metro.mint(address(oneInch), 1_000_000 ether);
    }

    function _distribute(uint256 amount) internal returns (uint256 pending) {
        usdc.mint(address(distributor), amount);
        vm.prank(operator);
        distributor.distribute(0);
        pending = distributor.pendingBuyback();
    }

    function _path() internal view returns (address[] memory path) {
        path = new address[](2);
        path[0] = address(usdc);
        path[1] = address(metro);
    }

    function _v2Data(address[] memory path, uint256 maxIn) internal pure returns (bytes memory) {
        return abi.encode(DOMAIN, uint8(0), maxIn, abi.encode(path));
    }

    function _desc(uint256 amount, uint256 minReturn) internal view returns (MockOneInchRouter.SwapDescription memory) {
        return MockOneInchRouter.SwapDescription({
            srcToken: IERC20(address(usdc)),
            dstToken: IERC20(address(metro)),
            srcReceiver: payable(executor),
            dstReceiver: payable(address(distributor)),
            amount: amount,
            minReturnAmount: minReturn,
            flags: 0
        });
    }

    function _oneInchData(address executor_, MockOneInchRouter.SwapDescription memory desc, bytes memory data)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(
            DOMAIN, uint8(2), desc.amount, abi.encodeCall(MockOneInchRouter.swap, (executor_, desc, data))
        );
    }

    function _oneInchData(MockOneInchRouter.SwapDescription memory desc) internal view returns (bytes memory) {
        return _oneInchData(executor, desc, hex"01");
    }

    function _buyback(uint256 amountIn, uint256 minOut, bytes memory data) internal returns (uint256) {
        vm.prank(operator);
        return distributor.buyback(amountIn, minOut, block.timestamp + DEADLINE_OFFSET, data);
    }

    function _expectBuybackRevert(bytes memory reason, uint256 amountIn, uint256 minOut, bytes memory data) internal {
        uint256 pendingBefore = distributor.pendingBuyback();
        uint256 usdcBefore = usdc.balanceOf(address(distributor));
        vm.prank(operator);
        if (reason.length == 0) vm.expectRevert();
        else vm.expectRevert(reason);
        distributor.buyback(amountIn, minOut, block.timestamp + DEADLINE_OFFSET, data);
        assertEq(distributor.pendingBuyback(), pendingBefore);
        assertEq(usdc.balanceOf(address(distributor)), usdcBefore);
    }

    function _err(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodePacked(selector);
    }

    function test_DistributeSetsAsideBuybackShare() public {
        assertEq(_distribute(GROSS), _expectedPending(GROSS));
        assertEq(usdc.balanceOf(address(distributor)), _expectedPending(GROSS));
    }

    function test_V2RouteBuysAndDeliversMetro() public {
        uint256 pending = _distribute(GROSS);
        uint256 expectedOut = pending * 1e12;

        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.BuybackExecuted(_recipient(), pending, expectedOut);
        assertEq(_buyback(pending, expectedOut, _v2Data(_path(), pending)), expectedOut);

        assertEq(metro.balanceOf(_recipient()), expectedOut);
        assertEq(metro.balanceOf(address(distributor)), 0);
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.balanceOf(address(distributor)), 0);
        assertEq(usdc.allowance(address(distributor), address(routerV2)), 0);
    }

    function test_OneInchRouteBuysAndDeliversMetro() public {
        uint256 pending = _distribute(GROSS);

        vm.expectEmit(true, false, false, true, address(distributor));
        emit MetroDistributorBase.BuybackExecuted(_recipient(), pending, pending);
        _buyback(pending, pending, _oneInchData(_desc(pending, pending)));

        assertEq(metro.balanceOf(_recipient()), pending);
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.allowance(address(distributor), address(oneInch)), 0);
    }

    function test_State_AmountChecks() public {
        bytes memory data = _v2Data(_path(), type(uint256).max);
        _expectBuybackRevert(_err(MetroDistributorBase.BuybackExceedsPending.selector), 1, 1, data);

        uint256 pending = _distribute(GROSS);
        _expectBuybackRevert(_err(MetroDistributorBase.ZeroAmount.selector), 0, 1, data);
        _expectBuybackRevert(_err(MetroDistributorBase.BuybackExceedsPending.selector), pending + 1, 1, data);
        _expectBuybackRevert(_err(MetroDistributorBase.InvalidSwapRequest.selector), pending, 0, data);

        vm.prank(operator);
        vm.expectRevert(MetroDistributorBase.InvalidSwapRequest.selector);
        distributor.buyback(pending, 1, block.timestamp, data);
    }

    function test_State_SlippageAndAccountingFailuresKeepPending() public {
        uint256 pending = _distribute(GROSS);
        bytes memory data = _v2Data(_path(), pending);

        routerV2.setOutPerIn(1e11);
        _expectBuybackRevert(_err(MetroDistributorBase.SlippageExceeded.selector), pending, pending * 1e12, data);
        routerV2.setOutPerIn(1e12);

        routerV2.setMisreport(true);
        _expectBuybackRevert(_err(MetroDistributorBase.SwapAccountingMismatch.selector), pending, 1, data);
        routerV2.setMisreport(false);

        routerV2.setUnderspend(true);
        _expectBuybackRevert(_err(MetroDistributorBase.SwapAccountingMismatch.selector), pending, 1, data);
        routerV2.setUnderspend(false);

        oneInch.setMisreport(true);
        _expectBuybackRevert(
            _err(MetroDistributorBase.SwapAccountingMismatch.selector), pending, 1, _oneInchData(_desc(pending, 1))
        );
    }

    function test_State_UnusableRouteRevertsWhileDistributeKeepsAccruing() public {
        uint256 pending = _distribute(GROSS);
        address[] memory path = _path();
        bytes memory invalid = _err(MetroDistributorBase.InvalidSwapRequest.selector);

        _expectBuybackRevert(invalid, pending, 1, abi.encode(keccak256("OTHER"), uint8(0), pending, abi.encode(path)));
        _expectBuybackRevert(invalid, pending, 1, abi.encode(DOMAIN, uint8(1), pending, abi.encode(path)));
        _expectBuybackRevert(invalid, pending, 1, abi.encode(DOMAIN, uint8(3), pending, abi.encode(path)));
        _expectBuybackRevert(invalid, pending, 1, _v2Data(path, 0));
        _expectBuybackRevert(invalid, pending, 1, _v2Data(path, pending - 1));

        uint256 routerMetro = metro.balanceOf(address(routerV2));
        vm.prank(address(routerV2));
        metro.transfer(outsider, routerMetro);
        _expectBuybackRevert(bytes(""), pending, 1, _v2Data(path, pending));

        distributor.setRouters(address(0), address(0));
        bytes memory unset = _err(MetroDistributorBase.RouterNotSet.selector);
        _expectBuybackRevert(unset, pending, 1, _v2Data(path, pending));
        _expectBuybackRevert(unset, pending, 1, _oneInchData(_desc(pending, 1)));

        assertEq(_distribute(GROSS), pending + _expectedPending(GROSS));
    }

    function test_State_V2PathChecks() public {
        uint256 pending = _distribute(GROSS);
        bytes memory invalid = _err(MetroDistributorBase.InvalidSwapRequest.selector);
        address[] memory path = _path();

        path[0] = address(metro);
        _expectBuybackRevert(invalid, pending, 1, _v2Data(path, pending));
        path[0] = address(usdc);
        path[1] = address(usdc);
        _expectBuybackRevert(invalid, pending, 1, _v2Data(path, pending));
        _expectBuybackRevert(invalid, pending, 1, _v2Data(new address[](1), pending));
    }

    function test_State_OneInchCalldataChecks() public {
        uint256 pending = _distribute(GROSS);
        bytes memory invalid = _err(MetroDistributorBase.InvalidSwapRequest.selector);
        MockOneInchRouter.SwapDescription memory desc;

        _expectBuybackRevert(invalid, pending, 1, _oneInchData(outsider, _desc(pending, 1), hex"01"));
        _expectBuybackRevert(invalid, pending, 1, _oneInchData(executor, _desc(pending, 1), ""));

        desc = _desc(pending, 1);
        desc.srcReceiver = payable(outsider);
        _expectBuybackRevert(invalid, pending, 1, _oneInchData(desc));
        desc = _desc(pending, 1);
        desc.srcToken = IERC20(address(metro));
        _expectBuybackRevert(invalid, pending, 1, _oneInchData(desc));
        desc = _desc(pending, 1);
        desc.dstToken = IERC20(address(usdc));
        _expectBuybackRevert(invalid, pending, 1, _oneInchData(desc));
        desc = _desc(pending, 1);
        desc.dstReceiver = payable(_recipient());
        _expectBuybackRevert(invalid, pending, 1, _oneInchData(desc));
        _expectBuybackRevert(
            invalid, pending, 1, abi.encode(DOMAIN, uint8(2), pending, _swapCall(_desc(pending - 1, 1)))
        );
        _expectBuybackRevert(invalid, pending, 2, _oneInchData(_desc(pending, 1)));
        for (uint256 flag = 1; flag <= 4; flag <<= 1) {
            desc = _desc(pending, 1);
            desc.flags = flag;
            _expectBuybackRevert(invalid, pending, 1, _oneInchData(desc));
        }

        bytes memory wrongSelector = _swapCall(_desc(pending, 1));
        wrongSelector[0] = 0x00;
        _expectBuybackRevert(invalid, pending, 1, abi.encode(DOMAIN, uint8(2), pending, wrongSelector));
    }

    function _swapCall(MockOneInchRouter.SwapDescription memory desc) internal view returns (bytes memory) {
        return abi.encodeCall(MockOneInchRouter.swap, (executor, desc, hex"01"));
    }

    function test_State_PartialBuybacksDrainPendingInChunks() public {
        uint256 pending = _distribute(GROSS);
        uint256 chunk = pending / 4;
        _buyback(chunk, 1, _v2Data(_path(), chunk));
        assertEq(distributor.pendingBuyback(), pending - chunk);
        _buyback(pending - chunk, 1, _oneInchData(_desc(pending - chunk, 1)));
        assertEq(distributor.pendingBuyback(), 0);
        assertEq(usdc.balanceOf(address(distributor)), 0);
    }

    function test_State_PendingAccumulatesAndIsNeverResplit() public {
        _distribute(GROSS);
        uint256 treasuryAfterFirst = usdc.balanceOf(treasury);
        uint256 pending = _distribute(GROSS);
        assertEq(pending, 2 * _expectedPending(GROSS));
        assertEq(usdc.balanceOf(treasury), 2 * treasuryAfterFirst);
        assertEq(usdc.balanceOf(address(distributor)), pending);

        vm.prank(operator);
        vm.expectRevert(MetroDistributorBase.ZeroAmount.selector);
        distributor.distribute(0);
    }

    function test_State_MaxAmountCapsOnlyTheUnreservedBalance() public {
        uint256 pending = _distribute(GROSS);
        usdc.mint(address(distributor), GROSS);
        vm.prank(operator);
        distributor.distribute(GROSS * 2);
        assertEq(distributor.pendingBuyback(), pending + _expectedPending(GROSS));
        assertEq(usdc.balanceOf(address(distributor)), distributor.pendingBuyback());
    }

    function test_State_RecipientIsReadAtBuybackTime() public {
        uint256 pending = _distribute(GROSS);
        address next = makeAddr("nextRecipient");
        _setRecipient(next);
        _buyback(pending, 1, _v2Data(_path(), pending));
        assertEq(metro.balanceOf(next), pending * 1e12);
    }

    function test_State_RescueClampsPendingToRemainingBalance() public {
        uint256 pending = _distribute(GROSS);
        distributor.rescueTokens(address(usdc), outsider, pending / 2);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);

        usdc.mint(address(distributor), 7e6);
        distributor.rescueTokens(address(usdc), outsider, 7e6);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);

        metro.mint(address(distributor), 1 ether);
        distributor.rescueTokens(address(metro), outsider, 1 ether);
        assertEq(distributor.pendingBuyback(), pending - pending / 2);
    }

    function test_OnlyOperatorBuysBack() public {
        uint256 pending = _distribute(GROSS);
        vm.prank(outsider);
        vm.expectRevert(MetroDistributorBase.UnauthorizedOperator.selector);
        distributor.buyback(pending, 1, block.timestamp + 1, _v2Data(_path(), pending));
    }

    function test_SetRoutersRequiresOwnerAndCode() public {
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", outsider));
        distributor.setRouters(address(0), address(0));

        vm.expectRevert(MetroDistributorBase.RouterNotContract.selector);
        distributor.setRouters(outsider, address(oneInch));
        vm.expectRevert(MetroDistributorBase.RouterNotContract.selector);
        distributor.setRouters(address(routerV2), outsider);

        vm.expectEmit(false, false, false, true, address(distributor));
        emit MetroDistributorBase.RoutersUpdated(address(0), address(oneInch));
        distributor.setRouters(address(0), address(oneInch));
        assertEq(distributor.routerV2(), address(0));
        assertEq(distributor.oneInchRouter(), address(oneInch));
    }
}

contract MetroDistributorV1BuybackTest is MetroDistributorBuybackTest {
    address internal polVault = makeAddr("polVault");

    function _deployDistributor() internal override returns (MetroDistributorBase) {
        return new MetroDistributorV1(address(xmetro), treasury, polVault, address(this));
    }

    function _recipient() internal view override returns (address) {
        return MetroDistributorV1(address(distributor)).polVault();
    }

    function _setRecipient(address recipient) internal override {
        MetroDistributorV1(address(distributor)).setPolVault(recipient);
    }

    function _expectedPending(uint256 gross) internal pure override returns (uint256) {
        return gross / 10;
    }
}

contract MetroDistributorV2BuybackTest is MetroDistributorBuybackTest {
    function _deployDistributor() internal override returns (MetroDistributorBase) {
        return new MetroDistributorV2(address(xmetro), treasury, address(this));
    }

    function _recipient() internal view override returns (address) {
        return MetroDistributorV2(address(distributor)).burnAddress();
    }

    function _setRecipient(address recipient) internal override {
        MetroDistributorV2(address(distributor)).setBurnAddress(recipient);
    }

    function _expectedPending(uint256 gross) internal pure override returns (uint256) {
        return gross / 5;
    }
}
