// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IOneInchAggregationRouterV6, IUniswapV2Router02} from "./XMetroDeFiAdapter.sol";

interface IxMETRO {
    function depositRewards(uint256 amount) external;
    function rewardToken() external view returns (IERC20);
    function METRO() external view returns (IERC20);
}

interface ICommissionVault {
    function requiredTopUp() external view returns (uint256);
    function usdc() external view returns (address);
    function distributor() external view returns (address);
    function migrationFinalized() external view returns (bool);
    function paused() external view returns (bool);
}

interface IRateLimitedForwarder {
    function tryForward() external returns (uint256 forwarded);
    function token() external view returns (IERC20);
}

abstract contract MetroDistributorBase is Ownable2Step, ReentrancyGuardTransient {
    error ZeroXMetro();
    error ZeroTreasury();
    error UnauthorizedOperator();
    error InvalidOperator();
    error CommissionSplitEnabled();
    error InvalidCommissionSplitBps();
    error ZeroAmount();
    error ZeroCommissionVault();
    error CommissionVaultNotContract();
    error CommissionTokenMismatch();
    error CommissionDistributorMismatch();
    error CommissionVaultMigrationPending();
    error CommissionVaultPaused();
    error ForwarderTokenMismatch();
    error InvalidRecipient();
    error BuybackExceedsPending();
    error InvalidSwapRequest();
    error RouterNotSet();
    error RouterNotContract();
    error SwapAccountingMismatch();
    error SlippageExceeded();

    using SafeERC20 for IERC20;

    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint8 private constant DEX_V2 = 0;
    uint8 private constant DEX_ONEINCH = 2;
    bytes32 private constant SWAP_DATA_DOMAIN = keccak256("XMETRO_SWAP_V2");
    uint256 private constant ONEINCH_FORBIDDEN_FLAGS = 7;

    IxMETRO public immutable xMETRO;
    IERC20 public immutable rewardToken;
    IERC20 public immutable metro;

    mapping(address => bool) public operators;

    address public commissionVault;
    uint16 public maxCommissionSplitBps;
    IRateLimitedForwarder public forwarder;
    address public treasury;
    uint256 public pendingBuyback;
    address public routerV2;
    address public oneInchRouter;

    event OperatorUpdated(address indexed operator, bool allowed);
    event CommissionVaultUpdated(address indexed oldVault, address indexed newVault);
    event MaxCommissionSplitBpsUpdated(uint16 oldBps, uint16 newBps);
    event ForwarderUpdated(address indexed oldForwarder, address indexed newForwarder);
    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event RoutersUpdated(address routerV2, address oneInchRouter);
    event TokensRescued(address indexed token, address indexed to, uint256 amount);
    event ForwarderPulled(address indexed forwarder, uint256 amount);
    event CommissionToppedUp(address indexed vault, uint256 amount);
    event CommissionSkipped(address indexed vault, bytes4 reason);
    event TreasuryPaid(address indexed treasury, uint256 amount);
    event RewardsDistributed(address indexed caller, uint256 amount, uint64 timestamp);
    event Distributed(
        address indexed caller,
        uint256 grossAmount,
        uint256 commissionAmount,
        uint256 stakerAmount,
        uint256 treasuryAmount,
        uint256 marketSupportAmount,
        uint64 timestamp
    );
    event BuybackExecuted(address indexed recipient, uint256 usdcIn, uint256 metroOut);

    constructor(address xMetro_, address treasury_, address owner_) Ownable(owner_) {
        require(xMetro_ != address(0), ZeroXMetro());
        xMETRO = IxMETRO(xMetro_);
        rewardToken = IxMETRO(xMetro_).rewardToken();
        metro = IxMETRO(xMetro_).METRO();
        _setTreasury(treasury_);
    }

    modifier onlyOperator() {
        require(operators[msg.sender], UnauthorizedOperator());
        _;
    }

    function setOperator(address operator, bool allowed) external onlyOwner {
        require(operator != address(0), InvalidOperator());
        operators[operator] = allowed;
        emit OperatorUpdated(operator, allowed);
    }

    function setCommissionVault(address vault) external onlyOwner {
        if (vault == address(0)) {
            require(maxCommissionSplitBps == 0, CommissionSplitEnabled());
        } else {
            _requireUsableCommissionVault(vault);
        }

        emit CommissionVaultUpdated(commissionVault, vault);
        commissionVault = vault;
    }

    function setMaxCommissionSplitBps(uint16 bps) external onlyOwner {
        require(bps <= BPS_DENOMINATOR, InvalidCommissionSplitBps());
        if (bps != 0) {
            _requireUsableCommissionVault(commissionVault);
        }

        emit MaxCommissionSplitBpsUpdated(maxCommissionSplitBps, bps);
        maxCommissionSplitBps = bps;
    }

    function setForwarder(address newForwarder) external onlyOwner {
        if (newForwarder != address(0)) {
            require(IRateLimitedForwarder(newForwarder).token() == rewardToken, ForwarderTokenMismatch());
        }

        emit ForwarderUpdated(address(forwarder), newForwarder);
        forwarder = IRateLimitedForwarder(newForwarder);
    }

    function setTreasury(address newTreasury) external onlyOwner {
        _setTreasury(newTreasury);
    }

    function setRouters(address routerV2_, address oneInchRouter_) external onlyOwner {
        require(
            (routerV2_ == address(0) || routerV2_.code.length != 0)
                && (oneInchRouter_ == address(0) || oneInchRouter_.code.length != 0),
            RouterNotContract()
        );
        routerV2 = routerV2_;
        oneInchRouter = oneInchRouter_;
        emit RoutersUpdated(routerV2_, oneInchRouter_);
    }

    function rescueTokens(address token, address to, uint256 amount) external onlyOwner {
        require(to != address(0), InvalidRecipient());
        IERC20(token).safeTransfer(to, amount);
        if (token == address(rewardToken)) {
            pendingBuyback = Math.min(pendingBuyback, rewardToken.balanceOf(address(this)));
        }
        emit TokensRescued(token, to, amount);
    }

    function distribute(uint256 maxAmount) external onlyOperator nonReentrant {
        IRateLimitedForwarder source = forwarder;
        uint256 balance = rewardToken.balanceOf(address(this));
        if (address(source) != address(0)) {
            source.tryForward();
            uint256 balanceAfterPull = rewardToken.balanceOf(address(this));
            if (balanceAfterPull != balance) {
                emit ForwarderPulled(address(source), balanceAfterPull - balance);
                balance = balanceAfterPull;
            }
        }
        uint256 grossAmount = balance - pendingBuyback;
        if (maxAmount != 0) grossAmount = Math.min(grossAmount, maxAmount);
        require(grossAmount != 0, ZeroAmount());

        uint256 commissionAmount = _topUpCommission(grossAmount);
        uint256 remainder = grossAmount - commissionAmount;
        (uint256 treasuryBps, uint256 marketSupportBps) = _bucketBps();
        uint256 treasuryAmount = Math.mulDiv(remainder, treasuryBps, BPS_DENOMINATOR);
        uint256 marketSupportAmount = Math.mulDiv(remainder, marketSupportBps, BPS_DENOMINATOR);
        uint256 stakerAmount = remainder - treasuryAmount - marketSupportAmount;

        if (treasuryAmount != 0) {
            address recipient = treasury;
            rewardToken.safeTransfer(recipient, treasuryAmount);
            emit TreasuryPaid(recipient, treasuryAmount);
        }

        if (marketSupportAmount != 0) pendingBuyback += _routeMarketSupport(marketSupportAmount, remainder);

        uint64 timestamp = uint64(block.timestamp);
        if (stakerAmount != 0) {
            rewardToken.forceApprove(address(xMETRO), stakerAmount);
            xMETRO.depositRewards(stakerAmount);
            rewardToken.forceApprove(address(xMETRO), 0);
            emit RewardsDistributed(msg.sender, stakerAmount, timestamp);
        }

        emit Distributed(
            msg.sender, grossAmount, commissionAmount, stakerAmount, treasuryAmount, marketSupportAmount, timestamp
        );
    }

    function buyback(uint256 amountIn, uint256 minMetroOut, uint256 deadline, bytes calldata swapData)
        external
        onlyOperator
        nonReentrant
        returns (uint256 metroOut)
    {
        require(amountIn != 0, ZeroAmount());
        require(amountIn <= pendingBuyback, BuybackExceedsPending());
        require(minMetroOut != 0 && deadline > block.timestamp, InvalidSwapRequest());
        pendingBuyback -= amountIn;

        metroOut = _swapToMetro(amountIn, minMetroOut, deadline, swapData);
        address recipient = _buybackRecipient();
        metro.safeTransfer(recipient, metroOut);
        emit BuybackExecuted(recipient, amountIn, metroOut);
    }

    function _bucketBps() internal view virtual returns (uint256 treasuryBps, uint256 marketSupportBps);

    function _routeMarketSupport(uint256 amount, uint256 remainder) internal virtual returns (uint256 buybackAmount);

    function _buybackRecipient() internal view virtual returns (address);

    function _swapToMetro(uint256 amountIn, uint256 minMetroOut, uint256 deadline, bytes calldata swapData)
        private
        returns (uint256 metroOut)
    {
        (bytes32 domain, uint8 dexType, uint256 maxIn, bytes memory routeData) =
            abi.decode(swapData, (bytes32, uint8, uint256, bytes));
        require(domain == SWAP_DATA_DOMAIN && maxIn != 0 && amountIn <= maxIn, InvalidSwapRequest());
        address router;
        if (dexType == DEX_V2) router = routerV2;
        else if (dexType == DEX_ONEINCH) router = oneInchRouter;
        else revert InvalidSwapRequest();
        require(router != address(0), RouterNotSet());

        uint256 usdcBefore = rewardToken.balanceOf(address(this));
        uint256 metroBefore = metro.balanceOf(address(this));
        rewardToken.forceApprove(router, amountIn);
        uint256 reported = dexType == DEX_V2
            ? _swapV2(router, amountIn, minMetroOut, deadline, routeData)
            : _swapOneInch(router, amountIn, minMetroOut, routeData);
        rewardToken.forceApprove(router, 0);

        metroOut = metro.balanceOf(address(this)) - metroBefore;
        require(
            usdcBefore - rewardToken.balanceOf(address(this)) == amountIn && reported == metroOut,
            SwapAccountingMismatch()
        );
        require(metroOut >= minMetroOut, SlippageExceeded());
    }

    function _swapV2(address router, uint256 amountIn, uint256 minMetroOut, uint256 deadline, bytes memory routeData)
        private
        returns (uint256)
    {
        address[] memory path = abi.decode(routeData, (address[]));
        require(
            path.length >= 2 && path[0] == address(rewardToken) && path[path.length - 1] == address(metro),
            InvalidSwapRequest()
        );
        uint256[] memory amounts =
            IUniswapV2Router02(router).swapExactTokensForTokens(amountIn, minMetroOut, path, address(this), deadline);
        return amounts[amounts.length - 1];
    }

    function _swapOneInch(address router, uint256 amountIn, uint256 minMetroOut, bytes memory routeData)
        private
        returns (uint256 returnAmount)
    {
        require(
            routeData.length >= 4 && bytes4(routeData) == IOneInchAggregationRouterV6.swap.selector,
            InvalidSwapRequest()
        );
        (address executor, IOneInchAggregationRouterV6.SwapDescription memory desc, bytes memory executorData) =
            abi.decode(_withoutSelector(routeData), (address, IOneInchAggregationRouterV6.SwapDescription, bytes));
        require(
            executor.code.length != 0 && desc.srcReceiver.code.length != 0 && executorData.length != 0
                && desc.srcToken == rewardToken && desc.dstToken == metro && desc.dstReceiver == address(this)
                && desc.amount == amountIn && desc.minReturnAmount >= minMetroOut
                && desc.flags & ONEINCH_FORBIDDEN_FLAGS == 0,
            InvalidSwapRequest()
        );
        (returnAmount,) = IOneInchAggregationRouterV6(router).swap(executor, desc, executorData);
    }

    function _withoutSelector(bytes memory data) private pure returns (bytes memory args) {
        args = new bytes(data.length - 4);
        assembly ("memory-safe") {
            mcopy(add(args, 32), add(data, 36), mload(args))
        }
    }

    function _topUpCommission(uint256 grossAmount) private returns (uint256 commissionAmount) {
        uint16 splitBps = maxCommissionSplitBps;
        if (splitBps == 0) return 0;

        address vault = commissionVault;
        bytes4 vaultError = _commissionVaultError(vault);
        if (vaultError != bytes4(0)) {
            emit CommissionSkipped(vault, vaultError);
            return 0;
        }

        uint256 cap = Math.mulDiv(grossAmount, splitBps, BPS_DENOMINATOR);
        commissionAmount = Math.min(cap, ICommissionVault(vault).requiredTopUp());
        if (commissionAmount != 0) {
            rewardToken.safeTransfer(vault, commissionAmount);
            emit CommissionToppedUp(vault, commissionAmount);
        }
    }

    function _setTreasury(address newTreasury) private {
        require(newTreasury != address(0), ZeroTreasury());
        emit TreasuryUpdated(treasury, newTreasury);
        treasury = newTreasury;
    }

    function _requireUsableCommissionVault(address vault) private view {
        bytes4 vaultError = _commissionVaultError(vault);
        if (vaultError != bytes4(0)) {
            assembly ("memory-safe") {
                mstore(0, vaultError)
                revert(0, 4)
            }
        }
    }

    function _commissionVaultError(address vault) private view returns (bytes4) {
        if (vault == address(0)) return ZeroCommissionVault.selector;
        if (vault.code.length == 0) return CommissionVaultNotContract.selector;
        if (ICommissionVault(vault).usdc() != address(rewardToken)) return CommissionTokenMismatch.selector;
        if (ICommissionVault(vault).distributor() != address(this)) return CommissionDistributorMismatch.selector;
        if (!ICommissionVault(vault).migrationFinalized()) return CommissionVaultMigrationPending.selector;
        if (ICommissionVault(vault).paused()) return CommissionVaultPaused.selector;
        return bytes4(0);
    }
}
