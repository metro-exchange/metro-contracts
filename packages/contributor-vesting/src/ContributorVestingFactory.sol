// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {ContributorVesting} from "./ContributorVesting.sol";
import {IXMetro} from "./IXMetro.sol";
import {Schedule, VestingSchedule} from "./VestingSchedule.sol";

/// @notice Deploys and registers independently funded grants with a common, fixed schedule.
contract ContributorVestingFactory is ReentrancyGuardTransient {
    using SafeERC20 for IXMetro;
    using VestingSchedule for Schedule;

    enum Filter {
        All,
        Active,
        AutoEnabled
    }

    error InvalidPage();
    error OnlyAdmin();
    error InvalidAddress();
    error InvalidSchedule();
    error InvalidId();
    error InvalidAllocation();
    error InvalidBeneficiary();
    error FundingMismatch();
    error NotPendingBeneficiary();
    error NoPendingRecovery();

    event RecoveryProposed(bytes32 indexed id, address indexed grant, address indexed next, address current);
    event RecoveryCancelled(bytes32 indexed id, address indexed grant, address indexed cancelled);
    event BeneficiaryChanged(bytes32 indexed id, address indexed previous, address indexed current, address grant);

    event GrantRevoked(bytes32 indexed id, address indexed grant, address indexed admin, uint128 shares);
    event GrantCreated(
        bytes32 indexed id,
        address indexed grant,
        address indexed beneficiary,
        uint128 allocation,
        uint64 start,
        uint64 cliff,
        uint64 end
    );

    address public immutable admin;
    IXMetro public immutable xMetro;
    IERC20 public immutable rewardToken;
    Schedule private _schedule;

    mapping(bytes32 => address) public grantById;
    mapping(address => bytes32) public grantIdOf;
    address[] private _grants;
    mapping(address => address[]) private _walletGrants;
    mapping(address => uint256) private _walletIndex;

    modifier onlyAdmin() {
        if (msg.sender != admin) revert OnlyAdmin();
        _;
    }

    constructor(address admin_, address xMetro_, Schedule memory rules) {
        if (admin_ == address(0) || xMetro_.code.length == 0) revert InvalidAddress();
        admin = admin_;
        xMetro = IXMetro(xMetro_);
        rewardToken = xMetro.rewardToken();
        if (address(rewardToken).code.length == 0 || address(rewardToken) == xMetro_) revert InvalidAddress();
        if (rules.unlockNumerator == 0 || rules.unlockNumerator >= rules.unlockDenominator) revert InvalidSchedule();
        rules.dates(1);
        _schedule = rules;
    }

    function schedule() external view returns (Schedule memory) {
        return _schedule;
    }

    function previewSchedule(uint64 start) external view returns (uint64 cliff, uint64 end) {
        return _schedule.dates(start);
    }

    /// @notice Deploy and fund a grant directly from the admin's approved xMETRO balance.
    function create(bytes32 id, address beneficiary, uint128 allocation, uint64 start)
        external
        onlyAdmin
        nonReentrant
        returns (address grant)
    {
        if (id == 0 || grantById[id] != address(0)) revert InvalidId();
        if (allocation == 0) revert InvalidAllocation();
        _validateBeneficiary(beneficiary);

        ContributorVesting vesting = new ContributorVesting(xMetro, id, beneficiary, allocation, start, _schedule);
        grant = address(vesting);
        if (beneficiary == grant) revert InvalidBeneficiary();
        uint256 beforeBalance = xMetro.balanceOf(grant);
        xMetro.safeTransferFrom(admin, grant, allocation);
        if (xMetro.balanceOf(grant) != beforeBalance + allocation) revert FundingMismatch();

        grantById[id] = grant;
        grantIdOf[grant] = id;
        _grants.push(grant);
        _addToWallet(beneficiary, grant);
        emit GrantCreated(id, grant, beneficiary, allocation, start, vesting.cliff(), vesting.end());
    }

    /// @notice Return only the unvested shares to the admin. Unpaid earnings stay with the grant.
    function revoke(bytes32 id) external onlyAdmin nonReentrant returns (uint128 shares) {
        ContributorVesting grant = _grant(id);
        shares = grant.revoke(admin);
        emit GrantRevoked(id, address(grant), admin, shares);
    }

    /// @notice The current beneficiary proposes a new wallet and keeps control until that wallet accepts.
    function proposeBeneficiary(bytes32 id, address next) external nonReentrant {
        ContributorVesting grant = _beneficiaryGrant(id);
        _validateBeneficiary(next);
        if (next == msg.sender) revert InvalidBeneficiary();
        grant.setPendingBeneficiary(next);
        emit RecoveryProposed(id, address(grant), next, msg.sender);
    }

    function cancelRecovery(bytes32 id) external nonReentrant {
        ContributorVesting grant = _beneficiaryGrant(id);
        address pending = grant.pendingBeneficiary();
        if (pending == address(0)) revert NoPendingRecovery();
        grant.setPendingBeneficiary(address(0));
        emit RecoveryCancelled(id, address(grant), pending);
    }

    function acceptBeneficiary(bytes32 id) external nonReentrant {
        ContributorVesting grant = _grant(id);
        if (msg.sender != grant.pendingBeneficiary()) revert NotPendingBeneficiary();
        _validateBeneficiary(msg.sender);
        address previous = grant.beneficiary();
        grant.acceptBeneficiary();
        _moveGrant(previous, msg.sender, address(grant));
        emit BeneficiaryChanged(id, previous, msg.sender, address(grant));
    }

    function grantCount(address wallet) external view returns (uint256) {
        return _walletGrants[wallet].length;
    }

    function grantAt(address wallet, uint256 index) external view returns (address) {
        return _walletGrants[wallet][index];
    }

    function grantSummary(bytes32 id) external view returns (ContributorVesting.Summary memory) {
        return _grant(id).summary();
    }

    /// @notice Scan at most 50 grants in creation order. Advance to next even when no rows match.
    function listGrants(uint256 cursor, uint256 scanLimit, Filter filter)
        external
        view
        returns (ContributorVesting.Summary[] memory rows, uint256 next, uint256 total)
    {
        total = _grants.length;
        if (cursor > total || scanLimit == 0 || scanLimit > 50) revert InvalidPage();
        next = cursor + scanLimit;
        if (next > total) next = total;

        ContributorVesting[] memory matches = new ContributorVesting[](next - cursor);
        uint256 count;
        for (uint256 i = cursor; i < next; ++i) {
            ContributorVesting grant = ContributorVesting(_grants[i]);
            if (filter == Filter.Active && grant.status() != ContributorVesting.Status.Active) continue;
            if (filter == Filter.AutoEnabled && !grant.autocompoundEnabled()) continue;
            matches[count++] = grant;
        }
        rows = new ContributorVesting.Summary[](count);
        for (uint256 i; i < count; ++i) {
            rows[i] = matches[i].summary();
        }
    }

    function _validateBeneficiary(address wallet) private view {
        if (wallet == address(0) || wallet == address(this) || grantIdOf[wallet] != 0) revert InvalidBeneficiary();
    }

    function _addToWallet(address wallet, address grant) private {
        _walletIndex[grant] = _walletGrants[wallet].length;
        _walletGrants[wallet].push(grant);
    }

    function _moveGrant(address from, address to, address grant) private {
        address[] storage grants = _walletGrants[from];
        uint256 index = _walletIndex[grant];
        uint256 last = grants.length - 1;
        if (index != last) {
            address lastGrant = grants[last];
            grants[index] = lastGrant;
            _walletIndex[lastGrant] = index;
        }
        grants.pop();
        _addToWallet(to, grant);
    }

    function _beneficiaryGrant(bytes32 id) private view returns (ContributorVesting grant) {
        grant = _grant(id);
        if (msg.sender != grant.beneficiary()) revert ContributorVesting.OnlyBeneficiary();
    }

    function _grant(bytes32 id) private view returns (ContributorVesting grant) {
        grant = ContributorVesting(grantById[id]);
        if (address(grant) == address(0)) revert InvalidId();
    }
}
