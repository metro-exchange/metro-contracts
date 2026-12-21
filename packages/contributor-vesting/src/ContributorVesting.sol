// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {IXMetro} from "./IXMetro.sol";
import {Schedule, VestingSchedule} from "./VestingSchedule.sol";

/// @notice Holds one grant of staked xMETRO. Any shares above the remaining lock are available immediately.
contract ContributorVesting is ReentrancyGuardTransient {
    using SafeERC20 for IXMetro;
    using SafeERC20 for IERC20;
    using VestingSchedule for Schedule;

    enum Status {
        Scheduled,
        Active,
        Completed,
        Revoked
    }

    struct Summary {
        bytes32 id;
        address grant;
        address beneficiary;
        address pendingBeneficiary;
        uint64 start;
        uint64 cliff;
        uint64 end;
        Status status;
        uint64 revokedAt;
        uint128 amountReturned;
        uint128 allocation;
        uint256 vested;
        uint256 locked;
        uint256 releasable;
        uint256 totalReleased;
        uint256 pendingUSDC;
        uint256 heldUSDC;
        bool autocompoundEnabled;
    }

    error OnlyFactory();
    error OnlyBeneficiary();
    error NothingLocked();
    error Shortfall();

    event RewardsClaimed(bytes32 indexed id, address indexed beneficiary, uint256 amount);
    event AutocompoundUpdated(bytes32 indexed id, address indexed beneficiary, bool enabled);
    event Compounded(bytes32 indexed id, address indexed beneficiary, uint256 shares);
    event Released(bytes32 indexed id, address indexed beneficiary, uint256 shares);

    address public immutable factory;
    IXMetro public immutable xMetro;
    IERC20 public immutable rewardToken;
    bytes32 public immutable id;
    uint128 public immutable allocation;
    uint64 public immutable start;
    uint64 public immutable cliff;
    uint64 public immutable end;
    uint32 public immutable unlockNumerator;
    uint32 public immutable unlockDenominator;

    address public beneficiary;
    uint64 public revokedAt;
    address public pendingBeneficiary;
    uint128 public amountReturned;
    uint256 public totalReleased;

    modifier onlyFactory() {
        if (msg.sender != factory) revert OnlyFactory();
        _;
    }

    modifier onlyBeneficiary() {
        if (msg.sender != beneficiary) revert OnlyBeneficiary();
        _;
    }

    /// @dev The factory validates the bindings and grant terms before registering this address.
    constructor(
        IXMetro xMetro_,
        bytes32 id_,
        address beneficiary_,
        uint128 allocation_,
        uint64 start_,
        Schedule memory rules
    ) {
        factory = msg.sender;
        xMetro = xMetro_;
        rewardToken = xMetro_.rewardToken();
        id = id_;
        beneficiary = beneficiary_;
        allocation = allocation_;
        start = start_;
        (cliff, end) = rules.dates(start_);
        unlockNumerator = rules.unlockNumerator;
        unlockDenominator = rules.unlockDenominator;
    }

    /// @notice Cumulative vested principal, including shares previously released.
    function vested() public view returns (uint256) {
        if (amountReturned != 0) return allocation - amountReturned;
        uint256 timestamp = block.timestamp;
        if (timestamp < cliff) return 0;
        if (timestamp >= end) return allocation;
        uint256 unlocked = uint256(allocation) * unlockNumerator / unlockDenominator;
        return unlocked + (allocation - unlocked) * (timestamp - cliff) / (end - cliff);
    }

    function locked() public view returns (uint256) {
        return _locked(vested());
    }

    function _locked(uint256 vestedShares) private view returns (uint256) {
        return allocation - amountReturned - vestedShares;
    }

    function releasable() public view returns (uint256) {
        return _available(locked());
    }

    function _available(uint256 reserved) private view returns (uint256) {
        uint256 balance = xMetro.balanceOf(address(this));
        if (balance < reserved) revert Shortfall();
        return balance - reserved;
    }

    function status() public view returns (Status) {
        if (amountReturned != 0) return Status.Revoked;
        uint256 timestamp = block.timestamp;
        if (timestamp < start) return Status.Scheduled;
        if (timestamp >= end) return Status.Completed;
        return Status.Active;
    }

    /// @notice Current schedule, payout and reward state for the registry.
    function summary() external view returns (Summary memory row) {
        row.id = id;
        row.grant = address(this);
        row.beneficiary = beneficiary;
        row.pendingBeneficiary = pendingBeneficiary;
        row.start = start;
        row.cliff = cliff;
        row.end = end;
        row.status = status();
        row.revokedAt = revokedAt;
        row.amountReturned = amountReturned;
        row.allocation = allocation;
        row.vested = vested();
        row.locked = _locked(row.vested);
        row.releasable = _available(row.locked);
        row.totalReleased = totalReleased;
        row.pendingUSDC = xMetro.claimable(address(this));
        row.heldUSDC = rewardToken.balanceOf(address(this));
        row.autocompoundEnabled = autocompoundEnabled();
    }

    /// @notice Pays vested principal and extra shares in xMETRO, leaving them staked.
    function release() external onlyBeneficiary nonReentrant returns (uint256 shares) {
        shares = releasable();
        if (shares == 0) return 0;
        totalReleased += shares;
        xMetro.safeTransfer(beneficiary, shares);
        emit Released(id, beneficiary, shares);
    }

    /// @notice Forward all USDC including any emergency payout received while xMETRO is paused.
    function claimRewards() external onlyBeneficiary nonReentrant returns (uint256 amount) {
        if (!xMetro.paused()) xMetro.claimRewards();
        amount = rewardToken.balanceOf(address(this));
        if (amount == 0) return 0;
        rewardToken.safeTransfer(beneficiary, amount);
        emit RewardsClaimed(id, beneficiary, amount);
    }

    /// @notice The live opt-in flag. The operator also needs a current strategy preference.
    function autocompoundEnabled() public view returns (bool) {
        return xMetro.autocompoundEnabled(address(this));
    }

    /// @notice Call again after a strategy change to refresh this grant's preference.
    function enableAutocompound() external onlyBeneficiary nonReentrant {
        xMetro.enableAutocompound();
        emit AutocompoundUpdated(id, beneficiary, true);
    }

    function disableAutocompound() external onlyBeneficiary nonReentrant {
        xMetro.disableAutocompound();
        emit AutocompoundUpdated(id, beneficiary, false);
    }

    /// @notice Compound once into this grant without changing the operator opt-in.
    function autocompound(uint256 minMetroOut, uint256 deadline, bytes calldata swapData)
        external
        onlyBeneficiary
        nonReentrant
        returns (uint256 shares)
    {
        shares = xMetro.autocompound(minMetroOut, deadline, swapData);
        emit Compounded(id, beneficiary, shares);
    }

    /// @dev The factory supplies its immutable admin. A positive return freezes vested principal.
    function revoke(address admin) external onlyFactory nonReentrant returns (uint128 shares) {
        // The lock never exceeds the uint128 allocation and is positive only before the uint64 end.
        shares = uint128(locked());
        if (shares == 0) revert NothingLocked();
        if (xMetro.balanceOf(address(this)) < shares) revert Shortfall();
        amountReturned = shares;
        revokedAt = uint64(block.timestamp);
        xMetro.safeTransfer(admin, shares);
    }

    /// @dev The factory validates the proposed wallet. Zero cancels the proposal.
    function setPendingBeneficiary(address next) external onlyFactory nonReentrant {
        pendingBeneficiary = next;
    }

    /// @dev The factory verifies the caller and moves the wallet index in the same transaction.
    function acceptBeneficiary() external onlyFactory nonReentrant {
        beneficiary = pendingBeneficiary;
        delete pendingBeneficiary;
    }
}
