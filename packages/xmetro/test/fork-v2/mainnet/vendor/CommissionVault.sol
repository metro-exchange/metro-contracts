// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ICommissionVault} from "./interfaces/ICommissionVault.sol";
import {IXMetroStaking} from "./interfaces/IXMetroStaking.sol";
import {ISwapExecutor} from "@metro/swap/src/ISwapExecutor.sol";

contract CommissionVault is ICommissionVault, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    struct PayoutBatch {
        address[] payouts;
        uint256[] amounts;
        uint256 count;
        uint256 totalIn;
    }

    uint256 public immutable settlementTimelock;
    // Independent clock for owner payout changes —
    // deliberately NOT the settlement slot's timelock.
    uint256 public immutable payoutTimelock;
    uint256 public constant MAX_MIN_CLAIM_AMOUNT = 100e6;
    uint256 public constant MAX_BATCH_SIZE = 200;

    IERC20 public immutable usdc;

    address public owner;
    address public operator;
    address public guardian;
    address public pendingOwner;
    address public distributor;
    bool public paused;

    // Split entitlement storage (HARD requirement: settlement writes ONLY the
    // amount, payout changes write ONLY the address — they must never clobber).
    mapping(bytes32 => address) public payoutAddress;
    mapping(bytes32 => uint256) public cumulativeAmount;
    // Cumulative claimed per code
    mapping(bytes32 => uint256) public claimed;

    // Pending settlement state: proposed cumulative amount per code, plus a
    // per-code in-batch dedup marker.
    mapping(bytes32 => uint256) internal _pendingAmount;
    mapping(bytes32 => bool) internal _pendingInBatch;
    bytes32[] internal _pendingCodeHashes;
    uint256 internal _pendingIncrease;
    uint256 public pendingActivationTime;

    // Single pending payout change per code, on its own independent clock.
    mapping(bytes32 => PendingPayoutChange) public pendingPayoutChange;

    // Aggregate counters
    uint256 public totalOwed;
    uint256 public totalClaimed;

    // Configuration
    uint256 public maxCodeDelta;
    uint256 public maxBatchDelta;
    uint256 public minClaimAmount;

    // Migration
    bool public migrationFinalized;
    ICommissionVault public migrationSource;
    uint256 public migrationRevision;
    uint256 private _sourceRevision;
    // Balances alone cannot detect missing zero-earning registrations or pre-registration overrides.
    uint256 public registeredCodeCount;
    uint256 public payoutTokenOverrideCount;

    address public swapExecutor;
    address public xMetro;
    mapping(address => bool) public payoutTokenAllowed;
    mapping(address => uint256) public payoutTokenMinAmount;
    mapping(address => uint256) public payoutTokenMinRate;
    mapping(bytes32 => address) public payoutTokenPreference;
    mapping(bytes32 => address) public payoutTokenOverride;

    // ── Modifiers ─────────────────────────────────────────────

    modifier onlyOwner() {
        _requireOwner();
        _;
    }

    modifier onlyOperator() {
        if (!(msg.sender == operator)) revert NotOperator();
        _;
    }

    modifier onlyGuardian() {
        if (!(msg.sender == guardian)) revert NotGuardian();
        _;
    }

    modifier whenLive() {
        _requireLive();
        _;
    }

    function _requireOwner() private view {
        if (msg.sender != owner) revert NotOwner();
    }

    function _requireLive() private view {
        if (paused) revert Paused();
        if (!migrationFinalized) revert MigrationNotFinalized();
    }

    // ── Constructor ───────────────────────────────────────────

    constructor(
        address _usdc,
        address _distributor,
        address _operator,
        address _guardian,
        uint256 _maxCodeDelta,
        uint256 _maxBatchDelta,
        bool _isMigrationTarget,
        uint256 _settlementTimelock,
        uint256 _payoutTimelock
    ) {
        if (!(_usdc != address(0))) revert ZeroUSDC();
        if (!(_distributor != address(0))) revert ZeroDistributor();
        if (!(_operator != address(0))) revert ZeroOperator();
        if (!(_guardian != address(0))) revert ZeroGuardian();
        if (!(_maxCodeDelta > 0)) revert ZeroMaxCodeDelta();
        if (!(_maxBatchDelta > 0)) revert ZeroMaxBatchDelta();
        if (!(_settlementTimelock >= 1 minutes)) revert TimelockTooShort();
        if (!(_payoutTimelock >= 1 minutes)) revert PayoutTimelockTooShort();

        usdc = IERC20(_usdc);
        distributor = _distributor;
        owner = msg.sender;
        operator = _operator;
        guardian = _guardian;
        maxCodeDelta = _maxCodeDelta;
        maxBatchDelta = _maxBatchDelta;
        migrationFinalized = !_isMigrationTarget;
        settlementTimelock = _settlementTimelock;
        payoutTimelock = _payoutTimelock;
    }

    // ── Operator functions ────────────────────────────────────

    /// @inheritdoc ICommissionVault
    function proposeSettlement(string[] calldata codes, uint256[] calldata cumulativeAmounts)
        external
        onlyOperator
        whenLive
    {
        uint256 len = codes.length;
        if (!(len > 0)) revert EmptyBatch();
        if (!(len == cumulativeAmounts.length)) revert LengthMismatch();
        if (!(len <= MAX_BATCH_SIZE)) revert BatchTooLarge();
        if (!(_pendingCodeHashes.length == 0)) revert PendingSettlementExists();

        uint256 batchIncrease = 0;

        for (uint256 i = 0; i < len; i++) {
            bytes32 codeHash = keccak256(bytes(codes[i]));
            if (!(!_pendingInBatch[codeHash])) revert DuplicateCodeInBatch();

            uint256 currentAmount = cumulativeAmount[codeHash];
            if (!(cumulativeAmounts[i] >= currentAmount)) revert CannotDecreaseAmount();

            uint256 increase = cumulativeAmounts[i] - currentAmount;
            if (!(increase <= maxCodeDelta)) revert ExceedsMaxCodeDelta();
            batchIncrease += increase;

            _pendingAmount[codeHash] = cumulativeAmounts[i];
            _pendingInBatch[codeHash] = true;
            _pendingCodeHashes.push(codeHash);
        }

        if (!(batchIncrease <= maxBatchDelta)) revert ExceedsMaxBatchDelta();

        _pendingIncrease = batchIncrease;
        pendingActivationTime = block.timestamp + settlementTimelock;

        emit SettlementProposed(pendingActivationTime, len, batchIncrease);
    }

    /// @inheritdoc ICommissionVault
    function processIncoming() external onlyOperator whenLive nonReentrant {
        uint256 balance = usdc.balanceOf(address(this));
        uint256 mustRetain = requiredReserve();

        if (balance <= mustRetain) {
            return;
        }

        uint256 surplus = balance - mustRetain;
        usdc.safeTransfer(distributor, surplus);

        emit IncomingProcessed(mustRetain, surplus);
    }

    /// @inheritdoc ICommissionVault
    function convertEligible(string[] calldata codes, ConversionQuote calldata quote, bytes calldata swapData)
        external
        onlyOperator
        nonReentrant
        whenLive
    {
        if (quote.token == address(0)) revert ZeroPayoutToken();
        _requireSelectable(quote.token);
        PayoutBatch memory batch = _settleEligible(codes, quote.token, payoutTokenMinAmount[quote.token]);
        if (batch.count == 0) return;

        _convertAndPay(batch, quote, swapData, _requiredRate(quote.token));
    }

    // ── Public functions ──────────────────────────────────────

    /// @inheritdoc ICommissionVault
    function activateSettlement() external whenLive {
        uint256 len = _pendingCodeHashes.length;
        if (!(len > 0)) revert NoPendingSettlement();
        if (!(block.timestamp >= pendingActivationTime)) revert TimelockNotExpired();

        uint256 totalIncrease = 0;

        for (uint256 i = 0; i < len; i++) {
            bytes32 codeHash = _pendingCodeHashes[i];
            uint256 newAmount = _pendingAmount[codeHash];
            uint256 priorAmount = cumulativeAmount[codeHash];

            totalIncrease += newAmount - priorAmount;
            cumulativeAmount[codeHash] = newAmount;

            delete _pendingAmount[codeHash];
            delete _pendingInBatch[codeHash];

            emit EntitlementUpdated(codeHash, payoutAddress[codeHash], newAmount);
        }

        totalOwed += totalIncrease;

        delete _pendingCodeHashes;
        _pendingIncrease = 0;
        pendingActivationTime = 0;

        emit SettlementActivated(len, totalIncrease);
    }

    /// @inheritdoc ICommissionVault
    function claim(string calldata code) external whenLive nonReentrant {
        bytes32 codeHash = keccak256(bytes(code));
        if (payoutToken(codeHash) != address(0)) revert PaidInToken();
        _settleOwnClaim(codeHash, address(0));
    }

    /// @inheritdoc ICommissionVault
    function claimConverted(string calldata code, ConversionQuote calldata quote, bytes calldata swapData)
        external
        whenLive
        nonReentrant
    {
        bytes32 codeHash = keccak256(bytes(code));
        address token = payoutToken(codeHash);
        if (token == address(0)) revert PaidInUsdc();
        if (token != quote.token) revert QuoteMismatch();
        _requireSelectable(token);
        uint256 owed = _settleOwnClaim(codeHash, token);

        uint256 minRate = payoutTokenOverride[codeHash] != address(0) ? _requiredRate(token) : 0;
        PayoutBatch memory batch = PayoutBatch(new address[](1), new uint256[](1), 1, owed);
        batch.payouts[0] = msg.sender;
        batch.amounts[0] = owed;
        _convertAndPay(batch, quote, swapData, minRate);
    }

    /// @inheritdoc ICommissionVault
    function setPayoutToken(string calldata code, address token) external whenLive {
        bytes32 codeHash = keccak256(bytes(code));
        address current = payoutAddress[codeHash];
        if (current == address(0)) revert CodeNotOnChain();
        if (msg.sender != current) revert WrongSender();
        if (pendingPayoutChange[codeHash].effectiveAt != 0) revert ChangePending();
        _requireSelectable(token);

        payoutTokenPreference[codeHash] = token;

        emit PayoutTokenSet(codeHash, token);
    }

    // ── Payout address changes ──

    /// @inheritdoc ICommissionVault
    function registerCode(string calldata code) external {
        _registerCode(code, msg.sender);
    }

    /// @inheritdoc ICommissionVault
    function registerCode(string calldata code, address payout) external {
        // Same self-service registration, but the affiliate can direct payouts to a
        // different wallet (e.g. a treasury or cold wallet) instead of the tx sender.
        // A zero payout means "no custom address given" and binds to the sender, so
        // the option stays optional however the caller encodes it.
        _registerCode(code, payout == address(0) ? msg.sender : payout);
    }

    function _registerCode(string calldata code, address payout) private {
        if (paused) revert Paused();
        bytes32 codeHash = keccak256(bytes(code));
        if (payoutAddress[codeHash] != address(0)) revert AlreadyRegistered();
        if (!migrationFinalized) revert MigrationNotFinalized();
        // Two guards, two windows: _pendingInBatch covers a proposed-but-not-yet-
        // activated batch (cumulativeAmount is still 0 then), cumulativeAmount the
        // activated one. Self-service stays blocked for either; owner binds via
        // ownerRegisterCode.
        if (!(!_pendingInBatch[codeHash])) revert SettlementPending();
        if (!(cumulativeAmount[codeHash] == 0)) revert CodeHasValue();
        payoutAddress[codeHash] = payout;
        registeredCodeCount++;
        emit CodeRegistered(codeHash, code, payout);
    }

    /// @inheritdoc ICommissionVault
    function changePayoutAddress(string calldata code, address newPayout) external whenLive {
        // Self-service, instant: the affiliate moves their own code's payout to a
        // new wallet in one tx, sent from the CURRENT payout address. No timelock — a
        // compromised key can already drain via claim(), so a delay here buys
        // nothing; the affiliate owns their wallet security. Owner-recovery
        // (ownerSetPayoutAddress, timelocked) remains for the lost-key case, so a
        // change is blocked while a recovery is pending on the shared slot.
        bytes32 codeHash = keccak256(bytes(code));
        address current = payoutAddress[codeHash];
        if (!(current != address(0))) revert CodeNotOnChain();
        if (!(msg.sender == current)) revert WrongSender();
        if (!(newPayout != address(0))) revert ZeroAddress();
        if (!(newPayout != current)) revert SameAddress();
        if (!(pendingPayoutChange[codeHash].effectiveAt == 0)) revert ChangePending();

        payoutAddress[codeHash] = newPayout;

        emit PayoutAddressChanged(codeHash, current, newPayout);
    }

    /// @inheritdoc ICommissionVault
    function activatePayoutChange(string calldata code) external whenLive {
        bytes32 codeHash = keccak256(bytes(code));
        PendingPayoutChange memory change = pendingPayoutChange[codeHash];
        if (!(change.effectiveAt != 0)) revert NoPendingChange();
        if (!(block.timestamp >= change.effectiveAt)) revert TimelockNotExpired();

        address old = payoutAddress[codeHash];
        payoutAddress[codeHash] = change.newPayout;
        delete pendingPayoutChange[codeHash];

        emit PayoutChangeActivated(codeHash, old, change.newPayout);
    }

    /// @inheritdoc ICommissionVault
    function cancelPayoutChange(string calldata code) external onlyGuardian {
        bytes32 codeHash = keccak256(bytes(code));
        PendingPayoutChange memory change = pendingPayoutChange[codeHash];
        if (!(change.effectiveAt != 0)) revert NoPendingChange();
        delete pendingPayoutChange[codeHash];

        emit PayoutChangeCancelled(codeHash, change.newPayout);
    }

    // ── View functions ────────────────────────────────────────

    /// @inheritdoc ICommissionVault
    function payoutToken(bytes32 codeHash) public view returns (address) {
        address forced = payoutTokenOverride[codeHash];
        // A disabled forced token suspends payout until the owner explicitly changes the deal.
        if (forced != address(0)) return forced;
        address selected = payoutTokenPreference[codeHash];
        return payoutTokenAllowed[selected] ? selected : address(0);
    }

    /// @inheritdoc ICommissionVault
    function entitlements(bytes32 codeHash) external view returns (address, uint256) {
        return (payoutAddress[codeHash], cumulativeAmount[codeHash]);
    }

    /// @inheritdoc ICommissionVault
    function getClaimable(string calldata code) external view returns (uint256) {
        bytes32 codeHash = keccak256(bytes(code));
        uint256 cumulative = cumulativeAmount[codeHash];
        uint256 alreadyClaimed = claimed[codeHash];
        if (cumulative <= alreadyClaimed) {
            return 0;
        }
        return cumulative - alreadyClaimed;
    }

    /// @inheritdoc ICommissionVault
    function getEntitlement(string calldata code) external view returns (address, uint256, uint256) {
        bytes32 codeHash = keccak256(bytes(code));
        return (payoutAddress[codeHash], cumulativeAmount[codeHash], claimed[codeHash]);
    }

    /// @inheritdoc ICommissionVault
    function requiredReserve() public view returns (uint256) {
        // Include pending increases so a surplus transfer cannot spend their funding.
        uint256 owed = totalOwed + _pendingIncrease;
        return owed >= totalClaimed ? owed - totalClaimed : 0;
    }

    /// @inheritdoc ICommissionVault
    function requiredTopUp() external view returns (uint256) {
        // The exact USDC the vault is short of its required reserve — what an external
        // distributor must push in so the vault can cover all outstanding commissions.
        uint256 reserve = requiredReserve();
        uint256 balance = usdc.balanceOf(address(this));
        return balance >= reserve ? 0 : reserve - balance;
    }

    // ── Guardian functions ────────────────────────────────────

    /// @inheritdoc ICommissionVault
    function cancelSettlement() external onlyGuardian {
        uint256 len = _pendingCodeHashes.length;
        if (!(len > 0)) revert NoPendingSettlement();

        for (uint256 i = 0; i < len; i++) {
            bytes32 codeHash = _pendingCodeHashes[i];
            delete _pendingAmount[codeHash];
            delete _pendingInBatch[codeHash];
        }

        delete _pendingCodeHashes;
        _pendingIncrease = 0;
        pendingActivationTime = 0;

        emit SettlementCancelled();
    }

    /// @inheritdoc ICommissionVault
    function pause() external onlyGuardian {
        paused = true;
        emit PauseChanged(true);
    }

    // ── Owner functions ───────────────────────────────────────

    /// @inheritdoc ICommissionVault
    function unpause() external onlyOwner {
        if (paused) migrationRevision++;
        paused = false;
        emit PauseChanged(false);
    }

    /// @inheritdoc ICommissionVault
    function ownerSetPayoutAddress(string calldata code, address newPayout) external onlyOwner {
        _beforeOwnerPayoutEdit();
        bytes32 codeHash = keccak256(bytes(code));
        if (!(payoutAddress[codeHash] != address(0))) revert CodeNotOnChain();
        if (!(newPayout != address(0))) revert ZeroAddress();
        if (!(pendingPayoutChange[codeHash].effectiveAt == 0)) revert ChangeAlreadyPending();

        // Owner recovery reuses the shared pending slot (guardian veto + public
        // activation for free).
        uint40 effectiveAt = uint40(block.timestamp + payoutTimelock);
        pendingPayoutChange[codeHash] = PendingPayoutChange({newPayout: newPayout, effectiveAt: effectiveAt});

        emit OwnerPayoutChangeProposed(codeHash, newPayout, effectiveAt);
    }

    function ownerRegisterCode(string calldata code, address payout) external onlyOwner {
        _beforeOwnerPayoutEdit();
        // Break-glass: no pending-settlement guard, unlike _registerCode — a
        // settlement never touches the payout, so there is nothing to race.
        bytes32 codeHash = keccak256(bytes(code));
        if (!(payoutAddress[codeHash] == address(0))) revert AlreadyRegistered();
        if (!(payout != address(0))) revert ZeroPayout();
        payoutAddress[codeHash] = payout;
        registeredCodeCount++;
        emit CodeRegistered(codeHash, code, payout);
    }

    /// @inheritdoc ICommissionVault
    function ownerDistribute(string[] calldata codes) external onlyOwner nonReentrant whenLive {
        PayoutBatch memory batch = _settleEligible(codes, address(0), 0);
        emit CommissionsDistributed(batch.count, batch.totalIn);
    }

    /// @inheritdoc ICommissionVault
    function distributeEligible(string[] calldata codes) external nonReentrant whenLive {
        if (!(msg.sender == operator || msg.sender == guardian || msg.sender == owner)) revert NotAuthorized();
        PayoutBatch memory batch = _settleEligible(codes, address(0), minClaimAmount);
        emit EligibleDistribution(msg.sender, batch.count, batch.totalIn, codes.length - batch.count);
    }

    /// @inheritdoc ICommissionVault
    function setOperator(address newOperator) external onlyOwner {
        if (!(newOperator != address(0))) revert ZeroOperator();
        emit OperatorUpdated(operator, newOperator);
        operator = newOperator;
    }

    /// @inheritdoc ICommissionVault
    function setGuardian(address newGuardian) external onlyOwner {
        if (!(newGuardian != address(0))) revert ZeroGuardian();
        emit GuardianUpdated(guardian, newGuardian);
        guardian = newGuardian;
    }

    /// @inheritdoc ICommissionVault
    function setDistributor(address newDistributor) external onlyOwner {
        if (!(newDistributor != address(0))) revert ZeroDistributor();
        emit DistributorUpdated(distributor, newDistributor);
        distributor = newDistributor;
    }

    /// @inheritdoc ICommissionVault
    function setSwapExecutor(address executor, address xMetro_) external onlyOwner {
        if (executor != address(0) && executor.code.length == 0) revert InvalidSwapExecutor();
        if (xMetro_ != address(0)) {
            if (xMetro_.code.length == 0 || xMetro_ == address(usdc)) revert InvalidPayoutToken();
            address metro = IXMetroStaking(xMetro_).METRO();
            if (metro.code.length == 0 || metro == address(usdc) || metro == xMetro_) revert InvalidPayoutToken();
        }
        // Executor rotation must not change the swap asset for an enabled token.
        if (xMetro_ != xMetro && (payoutTokenAllowed[xMetro] || payoutTokenAllowed[xMetro_])) {
            revert InvalidPayoutToken();
        }
        swapExecutor = executor;
        xMetro = xMetro_;
        emit SwapExecutorSet(executor, xMetro_);
    }

    /// @inheritdoc ICommissionVault
    function setPayoutTokenAllowed(address token, bool allowed) external onlyOwner {
        if (token == address(0)) revert ZeroPayoutToken();
        if (allowed && (token == address(usdc) || token == address(this) || token.code.length == 0)) {
            revert InvalidPayoutToken();
        }
        payoutTokenAllowed[token] = allowed;
        emit PayoutTokenAllowed(token, allowed);
    }

    /// @inheritdoc ICommissionVault
    function setPayoutTokenMinAmount(address token, uint256 newMinAmount) external onlyOwner {
        if (token == address(0)) revert ZeroPayoutToken();
        _requireValidMinimum(newMinAmount);
        emit PayoutTokenMinAmountUpdated(token, payoutTokenMinAmount[token], newMinAmount);
        payoutTokenMinAmount[token] = newMinAmount;
    }

    /// @inheritdoc ICommissionVault
    function setPayoutTokenMinRate(address token, uint256 minRate) external onlyOwner {
        if (token == address(0)) revert ZeroPayoutToken();
        emit PayoutTokenMinRateUpdated(token, payoutTokenMinRate[token], minRate);
        payoutTokenMinRate[token] = minRate;
    }

    /// @inheritdoc ICommissionVault
    function ownerSetPayoutToken(string calldata code, address token) external onlyOwner {
        _beforeOwnerPayoutEdit();
        _requireSelectable(token);
        bytes32 codeHash = keccak256(bytes(code));
        address previous = payoutTokenOverride[codeHash];
        if (previous == address(0) && token != address(0)) payoutTokenOverrideCount++;
        if (previous != address(0) && token == address(0)) payoutTokenOverrideCount--;
        payoutTokenOverride[codeHash] = token;
        emit PayoutTokenOverridden(codeHash, token);
    }

    /// @inheritdoc ICommissionVault
    function setMinClaimAmount(uint256 newMinClaimAmount) external onlyOwner {
        _requireValidMinimum(newMinClaimAmount);
        emit MinClaimAmountUpdated(minClaimAmount, newMinClaimAmount);
        minClaimAmount = newMinClaimAmount;
    }

    /// @inheritdoc ICommissionVault
    function setMaxCodeDelta(uint256 newMaxCodeDelta) external onlyOwner {
        if (!(newMaxCodeDelta > 0)) revert ZeroMaxCodeDelta();
        emit MaxCodeDeltaUpdated(maxCodeDelta, newMaxCodeDelta);
        maxCodeDelta = newMaxCodeDelta;
    }

    /// @inheritdoc ICommissionVault
    function setMaxBatchDelta(uint256 newMaxBatchDelta) external onlyOwner {
        if (!(newMaxBatchDelta > 0)) revert ZeroMaxBatchDelta();
        emit MaxBatchDeltaUpdated(maxBatchDelta, newMaxBatchDelta);
        maxBatchDelta = newMaxBatchDelta;
    }

    /// @inheritdoc ICommissionVault
    function seedClaimed(bytes32[] calldata codeHashes, uint256[] calldata amounts, address[] calldata payouts)
        external
        onlyOwner
    {
        if (migrationFinalized) revert MigrationAlreadyFinalized();
        if (address(migrationSource) != address(0)) revert InvalidMigrationSource();
        if (!(codeHashes.length == amounts.length && codeHashes.length == payouts.length)) revert LengthMismatch();
        if (!(codeHashes.length <= MAX_BATCH_SIZE)) revert BatchTooLarge();

        for (uint256 i = 0; i < codeHashes.length; i++) {
            if (!(codeHashes[i] != bytes32(0))) revert ZeroCodeHash();
            if (!(amounts[i] > 0)) revert ZeroAmount();
            if (!(payouts[i] != address(0))) revert ZeroPayout();
            if (payoutAddress[codeHashes[i]] != address(0) || cumulativeAmount[codeHashes[i]] != 0) {
                revert AlreadyKnown();
            }

            // Seed net-zero (cumulative == claimed) and bump both aggregates
            // together, so mustRetain stays correct and later settlements compute
            // their delta from the seeded baseline rather than from zero.
            payoutAddress[codeHashes[i]] = payouts[i];
            claimed[codeHashes[i]] = amounts[i];
            cumulativeAmount[codeHashes[i]] = amounts[i];
            totalClaimed += amounts[i];
            totalOwed += amounts[i];
            emit ClaimedSeeded(codeHashes[i], payouts[i], amounts[i]);
        }
        registeredCodeCount += codeHashes.length;
    }

    /// @inheritdoc ICommissionVault
    function seedFromVault(ICommissionVault source, bytes32[] calldata codeHashes) external onlyOwner {
        if (migrationFinalized) revert MigrationAlreadyFinalized();
        if (codeHashes.length == 0) revert EmptyBatch();
        if (codeHashes.length > MAX_BATCH_SIZE) revert BatchTooLarge();
        _checkMigrationSource(source);
        if (address(migrationSource) == address(0)) {
            if (totalOwed != 0 || registeredCodeCount != 0 || payoutTokenOverrideCount != 0) {
                revert InvalidMigrationSource();
            }
            migrationSource = source;
            _sourceRevision = source.migrationRevision();
        }

        for (uint256 i; i < codeHashes.length; i++) {
            bytes32 key = codeHashes[i];
            if (key == bytes32(0)) revert ZeroCodeHash();
            if (
                payoutAddress[key] != address(0) || cumulativeAmount[key] != 0 || payoutTokenOverride[key] != address(0)
            ) {
                revert AlreadyKnown();
            }
            (, uint40 effectiveAt) = source.pendingPayoutChange(key);
            if (effectiveAt != 0) revert ChangePending();
            (address payout, uint256 cumulative) = source.entitlements(key);
            uint256 paid = source.claimed(key);
            address forced = source.payoutTokenOverride(key);
            if (payout == address(0) && cumulative == 0 && forced == address(0)) revert CodeNotOnChain();
            if (paid > cumulative) revert InvalidMigrationSource();

            if (payout != address(0)) {
                payoutAddress[key] = payout;
                registeredCodeCount++;
            }
            if (forced != address(0)) {
                payoutTokenOverride[key] = forced;
                payoutTokenOverrideCount++;
            }
            payoutTokenPreference[key] = source.payoutTokenPreference(key);
            cumulativeAmount[key] = cumulative;
            claimed[key] = paid;
            totalOwed += cumulative;
            totalClaimed += paid;
            emit CodeMigrated(address(source), key, payout, cumulative, paid);
        }
    }

    // Keep one consistent snapshot even when the owner edits a paused source or resumes normal operations.
    function _beforeOwnerPayoutEdit() private {
        if (!migrationFinalized && address(migrationSource) != address(0)) revert MigrationNotFinalized();
        if (paused) migrationRevision++;
    }

    function _checkMigrationSource(ICommissionVault source) private view {
        if (
            address(source).code.length == 0 || !source.paused() || !source.migrationFinalized()
                || source.usdc() != usdc || source.pendingActivationTime() != 0
        ) revert InvalidMigrationSource();
        if (
            address(migrationSource) != address(0)
                && (source != migrationSource || source.migrationRevision() != _sourceRevision)
        ) {
            revert InvalidMigrationSource();
        }
    }

    /// @inheritdoc ICommissionVault
    function migrateBalance(address oldVault, uint256 amount) external onlyOwner nonReentrant {
        if (migrationFinalized) revert MigrationAlreadyFinalized();
        usdc.safeTransferFrom(oldVault, address(this), amount);
        emit BalanceMigrated(oldVault, amount);
    }

    /// @inheritdoc ICommissionVault
    function finalizeMigration() external onlyOwner {
        if (migrationFinalized) revert MigrationAlreadyFinalized();
        ICommissionVault source = migrationSource;
        if (address(source) != address(0)) {
            _checkMigrationSource(source);
            if (
                source.totalOwed() != totalOwed || source.totalClaimed() != totalClaimed
                    || source.registeredCodeCount() != registeredCodeCount
                    || source.payoutTokenOverrideCount() != payoutTokenOverrideCount
            ) revert IncompleteMigration();
            if (usdc.balanceOf(address(this)) < requiredReserve()) revert VaultUnderfunded();
        }
        migrationFinalized = true;
        emit MigrationFinalized();
    }

    /// @inheritdoc ICommissionVault
    function rescueToken(address token, address to, uint256 amount) external onlyOwner nonReentrant {
        IERC20(token).safeTransfer(to, amount);
        emit TokenRescued(token, to, amount);
    }

    /// @inheritdoc ICommissionVault
    function transferOwnership(address newOwner) external onlyOwner {
        if (!(newOwner != address(0))) revert ZeroAddress();
        if (!(newOwner != owner)) revert AlreadyOwner();
        pendingOwner = newOwner;
        emit OwnershipTransferProposed(owner, newOwner);
    }

    /// @inheritdoc ICommissionVault
    function acceptOwnership() external {
        if (!(msg.sender == pendingOwner)) revert NotPendingOwner();
        emit OwnershipTransferred(owner, pendingOwner);
        owner = pendingOwner;
        pendingOwner = address(0);
    }

    // ── Internal ──────────────────────────────────────────────

    function _requireSelectable(address token) private view {
        if (token != address(0) && !payoutTokenAllowed[token]) revert PayoutTokenNotAllowed();
    }

    function _requireValidMinimum(uint256 amount) private pure {
        if (amount > MAX_MIN_CLAIM_AMOUNT) revert ExceedsMaxMinClaim();
    }

    function _requiredRate(address token) private view returns (uint256 rate) {
        rate = payoutTokenMinRate[token];
        if (rate == 0) revert PayoutRateNotSet();
    }

    function _settleClaim(bytes32 codeHash, address payout, uint256 owed, address token) private {
        uint256 cumulative = cumulativeAmount[codeHash];
        claimed[codeHash] = cumulative;
        totalClaimed += owed;
        // Keep the original USDC Transfer and CommissionClaimed events together and in order.
        if (token == address(0)) usdc.safeTransfer(payout, owed);
        emit CommissionClaimed(codeHash, payout, owed, cumulative);
    }

    function _settleOwnClaim(bytes32 codeHash, address token) private returns (uint256 owed) {
        if (msg.sender != payoutAddress[codeHash]) revert WrongSender();
        owed = cumulativeAmount[codeHash] - claimed[codeHash];
        if (owed == 0) revert NothingToClaim();
        uint256 minAmount = token == address(0) ? minClaimAmount : payoutTokenMinAmount[token];
        if (owed < minAmount) revert BelowMinimumClaim();
        if (owed > usdc.balanceOf(address(this))) revert VaultUnderfunded();
        _settleClaim(codeHash, msg.sender, owed, token);
    }

    function _settleEligible(string[] calldata codes, address token, uint256 minAmount)
        private
        returns (PayoutBatch memory batch)
    {
        uint256 len = codes.length;
        if (len == 0) revert EmptyBatch();
        if (len > MAX_BATCH_SIZE) revert BatchTooLarge();

        if (token != address(0)) {
            batch.payouts = new address[](len);
            batch.amounts = new uint256[](len);
        }
        for (uint256 i = 0; i < len; i++) {
            bytes32 codeHash = keccak256(bytes(codes[i]));
            address payout = payoutAddress[codeHash];
            uint256 owed = cumulativeAmount[codeHash] - claimed[codeHash];
            if (
                payout == address(0) || payout == address(this) || pendingPayoutChange[codeHash].effectiveAt != 0
                    || payoutToken(codeHash) != token || owed == 0 || owed < minAmount
            ) {
                continue;
            }
            _settleClaim(codeHash, payout, owed, token);
            if (token != address(0)) {
                batch.payouts[batch.count] = payout;
                batch.amounts[batch.count] = owed;
            }
            batch.totalIn += owed;
            batch.count++;
        }
    }

    // Keep route encoding in the replaceable executor. The vault enforces the quote and checks both balances.
    function _swapOwed(ConversionQuote calldata quote, uint256 amountIn, bytes calldata swapData)
        private
        returns (uint256 amountOut)
    {
        address executor = swapExecutor;
        if (executor == address(0)) revert NoSwapExecutor();
        if (amountIn != quote.usdcIn) revert QuoteMismatch();
        if (quote.minAmountOut == 0) revert ZeroAmount();
        if (quote.deadline <= block.timestamp) revert QuoteExpired();
        bool staked = quote.token == xMetro;
        IERC20 bought = IERC20(staked ? IXMetroStaking(quote.token).METRO() : quote.token);

        uint256 balanceBefore = bought.balanceOf(address(this));
        _executeSwap(executor, bought, quote, swapData);
        amountOut = bought.balanceOf(address(this)) - balanceBefore;
        if (amountOut < quote.minAmountOut) revert SlippageExceeded();

        if (staked) amountOut = _stakeMetro(quote.token, bought, amountOut, balanceBefore);
    }

    function _executeSwap(address executor, IERC20 bought, ConversionQuote calldata quote, bytes calldata swapData)
        private
    {
        uint256 usdcBefore = usdc.balanceOf(address(this));
        if (usdcBefore < quote.usdcIn) revert VaultUnderfunded();
        usdc.forceApprove(executor, quote.usdcIn);
        ISwapExecutor(executor).swap(usdc, bought, quote.usdcIn, quote.minAmountOut, quote.deadline, swapData);
        usdc.forceApprove(executor, 0);
        if (usdc.balanceOf(address(this)) != usdcBefore - quote.usdcIn) revert ConversionAccountingMismatch();
    }

    function _stakeMetro(address staking, IERC20 metro, uint256 amount, uint256 metroBefore)
        private
        returns (uint256 shares)
    {
        uint256 sharesBefore = IERC20(staking).balanceOf(address(this));
        metro.forceApprove(staking, amount);
        uint256 minted = IXMetroStaking(staking).stake(amount);
        metro.forceApprove(staking, 0);
        shares = IERC20(staking).balanceOf(address(this)) - sharesBefore;
        if (shares == 0) revert ZeroAmount();
        if (shares != minted || metro.balanceOf(address(this)) != metroBefore) revert ConversionAccountingMismatch();
    }

    function _convertAndPay(
        PayoutBatch memory batch,
        ConversionQuote calldata quote,
        bytes calldata swapData,
        uint256 minRate
    ) private {
        address token = quote.token;
        uint256 heldBefore = IERC20(token).balanceOf(address(this));
        uint256 amountOut = _swapOwed(quote, batch.totalIn, swapData);

        // Split pro rata, paying the largest code last so it receives the rounding remainder.
        uint256 largest;
        for (uint256 i = 1; i < batch.count; i++) {
            if (batch.amounts[i] > batch.amounts[largest]) largest = i;
        }
        uint256 distributed;
        for (uint256 i; i < batch.count; i++) {
            if (i == largest) continue;
            uint256 share = Math.mulDiv(amountOut, batch.amounts[i], batch.totalIn);
            distributed += share;
            _sendConverted(token, batch.payouts[i], share, batch.amounts[i], minRate);
        }
        _sendConverted(token, batch.payouts[largest], amountOut - distributed, batch.amounts[largest], minRate);
        if (IERC20(token).balanceOf(address(this)) != heldBefore) revert ConversionAccountingMismatch();
        emit CommissionsConverted(token, batch.count, batch.totalIn, amountOut);
    }

    function _sendConverted(address token, address payout, uint256 amount, uint256 usdcIn, uint256 minRate) private {
        if (amount == 0) revert ZeroAmount();
        // Check the final rate per code, including stake conversion and share rounding.
        if (minRate != 0 && Math.mulDiv(amount, 1e6, usdcIn) < minRate) revert SlippageExceeded();
        uint256 beforeBalance = IERC20(token).balanceOf(payout);
        IERC20(token).safeTransfer(payout, amount);
        if (IERC20(token).balanceOf(payout) != beforeBalance + amount) revert ConversionAccountingMismatch();
    }
}
