// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

contract LedgerClaim is Ownable2Step, Pausable, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error ZeroAmount();
    error LengthMismatch();
    error AlreadyAllocated(address account);
    error AlreadyFinalized();
    error NotFinalized();
    error NoAllocation(address account);
    error AlreadyClaimed(address account);

    event Allocated(address indexed account, uint256 amount);
    event Finalized(uint256 totalAllocated, uint256 accountCount);
    event Claimed(address indexed account, uint256 amount);
    event Withdrawn(IERC20 indexed token, address indexed to, uint256 amount);

    IERC20 public immutable claimToken;
    address public immutable treasury;
    address public immutable burnVault;

    mapping(address => uint256) public allocation;
    mapping(address => bool) public claimed;
    uint256 public totalAllocated;
    uint256 public totalClaimed;
    uint256 public accountCount;
    bool public finalized;

    modifier whenLoading() {
        if (finalized) revert AlreadyFinalized();
        _;
    }

    modifier whenFinalized() {
        if (!finalized) revert NotFinalized();
        _;
    }

    constructor(IERC20 claimToken_, address treasury_, address burnVault_, address initialOwner) Ownable(initialOwner) {
        if (address(claimToken_) == address(0) || treasury_ == address(0) || burnVault_ == address(0)) {
            revert ZeroAddress();
        }
        claimToken = claimToken_;
        treasury = treasury_;
        burnVault = burnVault_;
    }

    function load(address[] calldata accounts, uint256[] calldata amounts) external onlyOwner whenLoading {
        if (accounts.length != amounts.length) revert LengthMismatch();
        uint256 loaded;
        for (uint256 i; i < accounts.length; ++i) {
            (address account, uint256 amount) = (accounts[i], amounts[i]);
            if (account == address(0)) revert ZeroAddress();
            if (amount == 0) revert ZeroAmount();
            if (allocation[account] != 0) revert AlreadyAllocated(account);
            allocation[account] = amount;
            loaded += amount;
            emit Allocated(account, amount);
        }
        totalAllocated += loaded;
        accountCount += accounts.length;
    }

    function finalize() external onlyOwner whenLoading {
        finalized = true;
        emit Finalized(totalAllocated, accountCount);
    }

    function claim() external whenNotPaused whenFinalized nonReentrant {
        if (allocation[msg.sender] == 0) revert NoAllocation(msg.sender);
        if (claimed[msg.sender]) revert AlreadyClaimed(msg.sender);
        _pay(msg.sender);
    }

    function distribute(address[] calldata accounts) external onlyOwner whenFinalized nonReentrant {
        for (uint256 i; i < accounts.length; ++i) {
            address account = accounts[i];
            if (allocation[account] == 0) revert NoAllocation(account);
            if (!claimed[account]) _pay(account);
        }
    }

    function withdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        token.safeTransfer(to, amount);
        emit Withdrawn(token, to, amount);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function _pay(address account) private {
        uint256 amount = allocation[account];
        claimed[account] = true;
        totalClaimed += amount;
        claimToken.safeTransfer(account, amount);
        emit Claimed(account, amount);
    }
}
