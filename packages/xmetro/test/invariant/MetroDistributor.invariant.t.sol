// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import "forge-std/Test.sol";
import "forge-std/StdInvariant.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MetroToken} from "../../src/metro.sol";
import {xMETRO} from "../../src/xMETRO.sol";
import {MetroDistributorBase} from "../../src/MetroDistributorBase.sol";
import {MetroDistributorV1} from "../../src/MetroDistributorV1.sol";
import {MetroDistributorV2} from "../../src/MetroDistributorV2.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {MockCommissionVault} from "../mocks/MockCommissionVault.sol";
import {MetroDistributorFixture} from "../mocks/MetroDistributorFixture.sol";
import {MockOneInchExecutor, MockOneInchRouter} from "@metro/swap/test/mocks/MockOneInchRouter.sol";
import {MockRateLimitedForwarder} from "../mocks/MockRateLimitedForwarder.sol";
import {MockUniswapV2Router} from "@metro/swap/test/mocks/MockUniswapV2Router.sol";
import {SwapData} from "@metro/swap/test/SwapData.sol";
import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";

contract MetroDistributorInvariantTest is StdInvariant, MetroDistributorFixture {
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    xMETRO internal coreV1;
    xMETRO internal coreV2;
    MetroDistributorV1 internal v1;
    MetroDistributorV2 internal v2;
    MockCommissionVault internal vault;
    MockRateLimitedForwarder internal forwarderV1;
    MockRateLimitedForwarder internal forwarderV2;
    MockUniswapV2Router internal uniswapRouter;
    MockOneInchRouter internal oneInchRouter;
    SwapExecutor internal swapper;
    MetroDistributorHandler internal handler;

    address internal treasuryV1 = makeAddr("treasuryV1");
    address internal treasuryV2 = makeAddr("treasuryV2");
    address internal polVault = makeAddr("polVault");

    function setUp() public {
        _deployTokens();
        coreV1 = _deployCoreWithStaker(1 ether);
        coreV2 = _deployCoreWithStaker(1 ether);

        v1 = new MetroDistributorV1(address(coreV1), treasuryV1, polVault, address(this));
        v2 = new MetroDistributorV2(address(coreV2), treasuryV2, address(this));
        coreV1.setRewardDistributor(address(v1));
        coreV2.setRewardDistributor(address(v2));
        vault = new MockCommissionVault(address(usdc), 0, address(v1));
        v1.setCommissionVault(address(vault));
        forwarderV1 = new MockRateLimitedForwarder(address(usdc), address(v1));
        forwarderV2 = new MockRateLimitedForwarder(address(usdc), address(v2));
        v1.setForwarder(address(forwarderV1));
        v2.setForwarder(address(forwarderV2));
        uniswapRouter = new MockUniswapV2Router();
        oneInchRouter = new MockOneInchRouter();
        swapper = new SwapExecutor(address(this), address(uniswapRouter), address(oneInchRouter));
        swapper.setCaller(address(v1), true);
        swapper.setCaller(address(v2), true);
        v1.setSwapExecutor(address(swapper));
        v2.setSwapExecutor(address(swapper));

        handler = new MetroDistributorHandler(
            v1, v2, usdc, metro, vault, forwarderV1, forwarderV2, uniswapRouter, oneInchRouter
        );
        usdc.transferOwnership(address(handler));
        metro.setMinter(address(handler), true);
        _handOver(v1);
        _handOver(v2);

        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = handler.inject.selector;
        selectors[1] = handler.setReleasable.selector;
        selectors[2] = handler.setCommission.selector;
        selectors[3] = handler.setBucketBps.selector;
        selectors[4] = handler.distributeV1.selector;
        selectors[5] = handler.distributeV2.selector;
        selectors[6] = handler.buybackV1.selector;
        selectors[7] = handler.buybackV2.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function _handOver(MetroDistributorBase distributor) internal {
        distributor.setOperator(address(handler), true);
        distributor.transferOwnership(address(handler));
        vm.prank(address(handler));
        distributor.acceptOwnership();
    }

    function invariant_V1UsdcIsNeverCreatedOrLost() public view {
        assertEq(
            usdc.balanceOf(address(coreV1)) + usdc.balanceOf(address(vault)) + usdc.balanceOf(treasuryV1)
                + usdc.balanceOf(polVault) + usdc.balanceOf(address(v1)) + usdc.balanceOf(address(forwarderV1))
                + usdc.balanceOf(address(uniswapRouter)),
            handler.injectedV1()
        );
    }

    function invariant_V2UsdcIsNeverCreatedOrLost() public view {
        assertEq(
            usdc.balanceOf(address(coreV2)) + usdc.balanceOf(treasuryV2) + usdc.balanceOf(address(v2))
                + usdc.balanceOf(address(forwarderV2)) + usdc.balanceOf(address(oneInchRouter)),
            handler.injectedV2()
        );
    }

    function invariant_PendingBuybackIsBackedByBalance() public view {
        assertGe(usdc.balanceOf(address(v1)), v1.pendingBuyback());
        assertGe(usdc.balanceOf(address(v2)), v2.pendingBuyback());
    }

    function invariant_NoResidualAllowances() public view {
        assertEq(usdc.allowance(address(v1), address(coreV1)), 0);
        assertEq(usdc.allowance(address(v2), address(coreV2)), 0);
        assertEq(usdc.allowance(address(v1), address(swapper)), 0);
        assertEq(usdc.allowance(address(v2), address(swapper)), 0);
        assertEq(usdc.allowance(address(swapper), address(uniswapRouter)), 0);
        assertEq(usdc.allowance(address(swapper), address(oneInchRouter)), 0);
    }

    function invariant_BoughtMetroReachesRecipients() public view {
        assertEq(metro.balanceOf(polVault), handler.metroBoughtV1());
        assertEq(metro.balanceOf(DEAD), handler.metroBoughtV2());
        assertEq(metro.balanceOf(address(v1)) + metro.balanceOf(address(v2)), 0);
    }

    function invariant_SwapExecutorHoldsNoTokens() public view {
        assertEq(usdc.balanceOf(address(swapper)) + metro.balanceOf(address(swapper)), 0);
    }
}

contract MetroDistributorHandler is Test {
    MetroDistributorV1 internal immutable v1;
    MetroDistributorV2 internal immutable v2;
    ERC20Mintable internal immutable usdc;
    MetroToken internal immutable metro;
    MockCommissionVault internal immutable vault;
    MockRateLimitedForwarder internal immutable forwarderV1;
    MockRateLimitedForwarder internal immutable forwarderV2;
    MockUniswapV2Router internal immutable uniswapRouter;
    MockOneInchRouter internal immutable oneInchRouter;
    address internal immutable executor;

    uint256 public injectedV1;
    uint256 public injectedV2;
    uint256 public metroBoughtV1;
    uint256 public metroBoughtV2;

    constructor(
        MetroDistributorV1 v1_,
        MetroDistributorV2 v2_,
        ERC20Mintable usdc_,
        MetroToken metro_,
        MockCommissionVault vault_,
        MockRateLimitedForwarder forwarderV1_,
        MockRateLimitedForwarder forwarderV2_,
        MockUniswapV2Router uniswapRouter_,
        MockOneInchRouter oneInchRouter_
    ) {
        v1 = v1_;
        v2 = v2_;
        usdc = usdc_;
        metro = metro_;
        vault = vault_;
        forwarderV1 = forwarderV1_;
        forwarderV2 = forwarderV2_;
        uniswapRouter = uniswapRouter_;
        oneInchRouter = oneInchRouter_;
        executor = address(new MockOneInchExecutor());
    }

    function inject(uint96 amountSeed, bool toV2, bool viaForwarder) external {
        uint256 amount = bound(uint256(amountSeed), 1, 1_000_000e6);
        address target = toV2
            ? (viaForwarder ? address(forwarderV2) : address(v2))
            : (viaForwarder ? address(forwarderV1) : address(v1));
        usdc.mint(target, amount);
        if (toV2) injectedV2 += amount;
        else injectedV1 += amount;
    }

    function setReleasable(uint96 seed, bool toV2) external {
        (toV2 ? forwarderV2 : forwarderV1).setReleasable(bound(uint256(seed), 0, 1_000_000e6));
    }

    function setCommission(uint16 bpsSeed, uint96 targetSeed) external {
        vault.setTargetBalance(bound(uint256(targetSeed), 0, 10_000_000e6));
        v1.setMaxCommissionSplitBps(uint16(bound(uint256(bpsSeed), 0, 10_000)));
    }

    function setBucketBps(uint16 treasurySeed, uint16 buybackSeed) external {
        uint16 treasuryBps = uint16(bound(uint256(treasurySeed), 0, 10_000));
        uint16 buybackBps = uint16(bound(uint256(buybackSeed), 0, 10_000 - treasuryBps));
        v2.setBucketBps(10_000 - treasuryBps - buybackBps, treasuryBps, buybackBps);
    }

    function distributeV1(uint96 maxSeed) external {
        v1.distribute(bound(uint256(maxSeed), 0, 2_000_000e6));
    }

    function distributeV2(uint96 maxSeed) external {
        v2.distribute(bound(uint256(maxSeed), 0, 2_000_000e6));
    }

    function buybackV1(uint96 amountSeed) external {
        uint256 pending = v1.pendingBuyback();
        if (pending == 0) return;
        uint256 amount = bound(uint256(amountSeed), 1, pending);
        metro.mint(address(uniswapRouter), amount * uniswapRouter.outPerIn());
        metroBoughtV1 += v1.buyback(amount, 1, block.timestamp + 1, SwapData.v2(address(usdc), address(metro), amount));
    }

    function buybackV2(uint96 amountSeed) external {
        uint256 pending = v2.pendingBuyback();
        if (pending == 0) return;
        uint256 amount = bound(uint256(amountSeed), 1, pending);
        metro.mint(address(oneInchRouter), amount);
        MockOneInchRouter.SwapDescription memory desc = MockOneInchRouter.SwapDescription({
            srcToken: IERC20(address(usdc)),
            dstToken: IERC20(address(metro)),
            srcReceiver: payable(executor),
            dstReceiver: payable(address(v2.swapExecutor())),
            amount: amount,
            minReturnAmount: 1,
            flags: 0
        });
        bytes memory route = abi.encodeCall(MockOneInchRouter.swap, (executor, desc, hex"01"));
        metroBoughtV2 += v2.buyback(amount, 1, block.timestamp + 1, SwapData.oneInch(route, amount));
    }
}
