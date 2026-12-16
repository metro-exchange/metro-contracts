// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISwapExecutor} from "@metro/swap/src/ISwapExecutor.sol";

contract MockToken is ERC20 {
    constructor(string memory symbol) ERC20(symbol, symbol) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract FeeToken is MockToken {
    bool private immutable feeOnSender;

    constructor(bool feeOnSender_) MockToken("FEE") {
        feeOnSender = feeOnSender_;
    }

    function _update(address from, address to, uint256 amount) internal override {
        if (from != address(0) && amount != 0) {
            super._update(from, address(0), 1);
            if (!feeOnSender) amount--;
        }
        super._update(from, to, amount);
    }
}

contract FakeXMetro is ERC20 {
    address public immutable METRO;
    uint256 private metroPerShare = 1;
    bool private paused;
    bool private shortStake;

    constructor(address metro_) ERC20("xMETRO", "xMETRO") {
        METRO = metro_;
    }

    function setMetroPerShare(uint256 value) external {
        metroPerShare = value;
    }

    function setPaused(bool paused_) external {
        paused = paused_;
    }

    function setShortStake(bool value) external {
        shortStake = value;
    }

    function stake(uint256 amount) external returns (uint256 shares) {
        require(!paused, "xMETRO paused");
        IERC20(METRO).transferFrom(msg.sender, address(this), shortStake ? amount - 1 : amount);
        shares = amount / metroPerShare;
        _mint(msg.sender, shares);
    }
}

/// @notice Stand-in for packages/swap SwapExecutor, which needs via_ir and so cannot be compiled in this package.
/// The real executor is exercised with the vault in packages/xmetro/test/core/CommissionVaultConversion.integration.t.sol.
contract MockSwapExecutor is ISwapExecutor {
    uint256 public outPerIn = 1e12;
    bool private deliverShort;
    bool private underspend;
    address private reenterTarget;
    bytes private reenterData;

    function setOutPerIn(uint256 value) external {
        outPerIn = value;
    }

    function setDeliverShort(bool value) external {
        deliverShort = value;
    }

    function setUnderspend(bool value) external {
        underspend = value;
    }

    function setReenter(address target, bytes calldata data) external {
        reenterTarget = target;
        reenterData = data;
    }

    function swap(
        IERC20 tokenIn,
        IERC20 tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        uint256 deadline,
        bytes calldata
    ) external {
        require(deadline > block.timestamp, "Expired");
        tokenIn.transferFrom(msg.sender, address(this), underspend ? amountIn - 1 : amountIn);
        uint256 amountOut = amountIn * outPerIn;
        if (deliverShort) amountOut = minAmountOut - 1;
        else require(amountOut >= minAmountOut, "Slippage");
        MockToken(address(tokenOut)).mint(msg.sender, amountOut);

        if (reenterTarget != address(0)) {
            (bool ok, bytes memory err) = reenterTarget.call(reenterData);
            if (!ok) {
                assembly {
                    revert(add(err, 32), mload(err))
                }
            }
        }
    }
}
