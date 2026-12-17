// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {IMilestoneEscrow} from "./interfaces/IMilestoneEscrow.sol";

/// @title MilestoneEscrow
/// @notice ERC-20 milestone escrow with client approvals and binding arbitration.
/// @dev All outbound value is pull-based; withdrawals remain available while paused.
contract MilestoneEscrow is IMilestoneEscrow, EIP712, ReentrancyGuard, Pausable, Ownable {
    using SafeERC20 for IERC20;

    bytes32 public constant APPROVAL_TYPEHASH =
        keccak256("ApproveMilestone(uint256 escrowId,uint256 milestoneId,uint256 nonce,uint256 deadline)");
    uint16 public constant MAX_ARBITRATOR_FEE_BPS = 1_000;
    uint16 public constant BPS_DENOMINATOR = 10_000;

    uint8 private constant NO_CANCELLATION_REQUEST = 0;
    uint8 private constant CLIENT_CANCELLATION_REQUEST = 1;
    uint8 private constant CONTRACTOR_CANCELLATION_REQUEST = 2;

    uint256 public nextEscrowId;

    mapping(uint256 escrowId => Escrow escrow) public escrows;
    mapping(uint256 escrowId => Milestone[] milestones) private _milestones;
    mapping(address client => uint256 nonce) public nonces;

    /// @notice Amount owed to an account, indexed by token and account.
    mapping(address token => mapping(address account => uint256 amount)) public pendingWithdrawals;
    /// @notice Sum of milestone tranches still held for a token.
    mapping(address token => uint256 amount) public totalLockedByToken;
    /// @notice Sum of all user withdrawal credits for a token.
    mapping(address token => uint256 amount) public totalPendingByToken;

    /// @param initialOwner Address that can pause creation and funding.
    constructor(address initialOwner) EIP712("MilestoneEscrow", "1") Ownable(initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
    }

    /// @notice Creates an agreement with one or more milestone tranches.
    /// @dev The caller becomes the client. Milestone amounts are immutable after creation.
    function createEscrow(
        address contractor,
        address arbitrator,
        address token,
        uint96[] calldata milestoneAmounts,
        uint48 reviewWindow,
        uint16 arbitratorFeeBps
    ) external whenNotPaused returns (uint256 escrowId) {
        if (contractor == address(0) || arbitrator == address(0) || token == address(0)) {
            revert ZeroAddress();
        }
        if (milestoneAmounts.length == 0) revert EmptyMilestones();
        if (arbitratorFeeBps > MAX_ARBITRATOR_FEE_BPS) {
            revert InvalidArbitratorFee(arbitratorFeeBps);
        }

        escrowId = nextEscrowId++;
        escrows[escrowId] = Escrow({
            client: msg.sender,
            contractor: contractor,
            arbitrator: arbitrator,
            token: token,
            arbitratorFeeBps: arbitratorFeeBps
        });

        Milestone[] storage milestones = _milestones[escrowId];
        uint256 count = milestoneAmounts.length;
        for (uint256 i; i < count; ++i) {
            milestones.push(
                Milestone({
                    amount: milestoneAmounts[i],
                    reviewWindow: reviewWindow,
                    submittedAt: 0,
                    status: MilestoneStatus.CREATED,
                    cancellationRequester: NO_CANCELLATION_REQUEST,
                    deliverableHash: bytes32(0)
                })
            );
        }
        emit EscrowCreated(escrowId, msg.sender, contractor, arbitrator, token, count);
    }

    /// @notice Funds a created milestone from its client.
    /// @dev Fee-on-transfer and rebasing behavior is rejected by exact receipt accounting.
    function fundMilestone(uint256 escrowId, uint256 milestoneId) external nonReentrant whenNotPaused {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.client) revert Unauthorized(msg.sender);
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        _requireStatus(milestone, MilestoneStatus.CREATED);

        IERC20 token = IERC20(agreement.token);
        uint256 beforeBalance = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), milestone.amount);
        uint256 received = token.balanceOf(address(this)) - beforeBalance;
        if (received != milestone.amount) revert InvalidTokenAmount(milestone.amount, received);

        milestone.status = MilestoneStatus.FUNDED;
        totalLockedByToken[agreement.token] += milestone.amount;
        emit MilestoneFunded(escrowId, milestoneId, milestone.amount);
    }

    /// @notice Records the contractor's deliverable hash and starts the review period.
    function submitDeliverable(uint256 escrowId, uint256 milestoneId, bytes32 deliverableHash) external {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.contractor) revert Unauthorized(msg.sender);
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        _requireStatus(milestone, MilestoneStatus.FUNDED);
        if (block.timestamp > type(uint48).max) revert TimestampOverflow();

        milestone.deliverableHash = deliverableHash;
        milestone.submittedAt = uint48(block.timestamp);
        milestone.status = MilestoneStatus.SUBMITTED;
        emit DeliverableSubmitted(escrowId, milestoneId, deliverableHash, milestone.submittedAt);
    }

    /// @notice Approves a submitted milestone directly as the client.
    function approveMilestone(uint256 escrowId, uint256 milestoneId) external {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.client) revert Unauthorized(msg.sender);
        _approve(escrowId, milestoneId, agreement);
    }

    /// @notice Approves a milestone with an EIP-712 signature from the client.
    /// @dev Client nonces are shared across agreements, making every signature one-use.
    function approveWithSignature(uint256 escrowId, uint256 milestoneId, uint256 deadline, bytes calldata signature)
        external
    {
        if (block.timestamp > deadline) revert SignatureExpired(deadline);
        Escrow storage agreement = _escrow(escrowId);
        uint256 nonce = nonces[agreement.client];
        bytes32 structHash = keccak256(abi.encode(APPROVAL_TYPEHASH, escrowId, milestoneId, nonce, deadline));
        bytes32 digest = _hashTypedDataV4(structHash);
        if (!SignatureChecker.isValidSignatureNow(agreement.client, digest, signature)) {
            revert InvalidSignature();
        }

        nonces[agreement.client] = nonce + 1;
        _approve(escrowId, milestoneId, agreement);
    }

    /// @notice Releases a submitted milestone after its review window without a dispute.
    function claimAfterTimeout(uint256 escrowId, uint256 milestoneId) external {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.contractor) revert Unauthorized(msg.sender);
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        _requireStatus(milestone, MilestoneStatus.SUBMITTED);
        uint256 eligibleAt = uint256(milestone.submittedAt) + milestone.reviewWindow;
        if (block.timestamp <= eligibleAt) revert ReviewPeriodNotElapsed(eligibleAt);

        _releaseToContractor(escrowId, milestoneId, agreement, milestone);
    }

    /// @notice Freezes a funded or submitted milestone for either agreement party.
    function raiseDispute(uint256 escrowId, uint256 milestoneId) external {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.client && msg.sender != agreement.contractor) {
            revert Unauthorized(msg.sender);
        }
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        if (milestone.status != MilestoneStatus.FUNDED && milestone.status != MilestoneStatus.SUBMITTED) {
            revert InvalidState(milestone.status, MilestoneStatus.FUNDED);
        }
        milestone.status = MilestoneStatus.DISPUTED;
        emit DisputeRaised(escrowId, milestoneId, msg.sender);
    }

    /// @notice Resolves a dispute and credits each recipient without transferring tokens.
    /// @param contractorShareBps Contractor's share of the post-fee amount, from 0 to 10,000.
    function resolveDispute(uint256 escrowId, uint256 milestoneId, uint16 contractorShareBps) external {
        Escrow storage agreement = _escrow(escrowId);
        if (msg.sender != agreement.arbitrator) revert Unauthorized(msg.sender);
        if (contractorShareBps > BPS_DENOMINATOR) revert InvalidShare(contractorShareBps);
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        _requireStatus(milestone, MilestoneStatus.DISPUTED);

        uint256 amount = milestone.amount;
        uint256 fee = amount * agreement.arbitratorFeeBps / BPS_DENOMINATOR;
        uint256 distributable = amount - fee;
        uint256 contractorAmount = distributable * contractorShareBps / BPS_DENOMINATOR;
        uint256 clientAmount = distributable - contractorAmount;

        milestone.status = MilestoneStatus.RESOLVED;
        totalLockedByToken[agreement.token] -= amount;
        _credit(agreement.token, agreement.arbitrator, fee);
        _credit(agreement.token, agreement.contractor, contractorAmount);
        _credit(agreement.token, agreement.client, clientAmount);

        emit DisputeResolved(escrowId, milestoneId, uint96(contractorAmount), uint96(clientAmount), uint96(fee));
    }

    /// @notice Cancels an unfunded tranche or completes mutually agreed funded cancellation.
    /// @dev For a funded tranche, the first party records consent and the other party confirms.
    function cancelMilestone(uint256 escrowId, uint256 milestoneId) external {
        Escrow storage agreement = _escrow(escrowId);
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        if (milestone.status == MilestoneStatus.CREATED) {
            if (msg.sender != agreement.client) revert Unauthorized(msg.sender);
            milestone.status = MilestoneStatus.CANCELLED;
            emit MilestoneCancelled(escrowId, milestoneId);
            return;
        }
        _requireStatus(milestone, MilestoneStatus.FUNDED);
        bool isClient = msg.sender == agreement.client;
        bool isContractor = msg.sender == agreement.contractor;
        if (!isClient && !isContractor) revert Unauthorized(msg.sender);

        uint8 requester = isClient ? CLIENT_CANCELLATION_REQUEST : CONTRACTOR_CANCELLATION_REQUEST;
        if (milestone.cancellationRequester == NO_CANCELLATION_REQUEST) {
            milestone.cancellationRequester = requester;
            emit CancellationRequested(escrowId, milestoneId, msg.sender);
            return;
        }
        if (milestone.cancellationRequester == requester) revert Unauthorized(msg.sender);

        milestone.status = MilestoneStatus.CANCELLED;
        milestone.cancellationRequester = NO_CANCELLATION_REQUEST;
        totalLockedByToken[agreement.token] -= milestone.amount;
        _credit(agreement.token, agreement.client, milestone.amount);
        emit MilestoneCancelled(escrowId, milestoneId);
    }

    /// @notice Withdraws the caller's accumulated credit for a token.
    /// @dev Effects precede interaction; deliberately remains callable when paused.
    function withdraw(address token) external nonReentrant {
        uint256 amount = pendingWithdrawals[token][msg.sender];
        if (amount == 0) revert NothingToWithdraw();

        pendingWithdrawals[token][msg.sender] = 0;
        totalPendingByToken[token] -= amount;
        IERC20(token).safeTransfer(msg.sender, amount);
        emit Withdrawal(msg.sender, token, amount);
    }

    /// @notice Pauses escrow creation and funding in an emergency.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes escrow creation and funding.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Returns a milestone's full record.
    function getMilestone(uint256 escrowId, uint256 milestoneId) external view returns (Milestone memory) {
        _escrow(escrowId);
        return _milestone(escrowId, milestoneId);
    }

    function _approve(uint256 escrowId, uint256 milestoneId, Escrow storage agreement) private {
        Milestone storage milestone = _milestone(escrowId, milestoneId);
        _requireStatus(milestone, MilestoneStatus.SUBMITTED);
        _releaseToContractor(escrowId, milestoneId, agreement, milestone);
    }

    function _releaseToContractor(
        uint256 escrowId,
        uint256 milestoneId,
        Escrow storage agreement,
        Milestone storage milestone
    ) private {
        milestone.status = MilestoneStatus.APPROVED;
        totalLockedByToken[agreement.token] -= milestone.amount;
        _credit(agreement.token, agreement.contractor, milestone.amount);
        emit MilestoneApproved(escrowId, milestoneId);
    }

    function _credit(address token, address account, uint256 amount) private {
        if (amount == 0) return;
        pendingWithdrawals[token][account] += amount;
        totalPendingByToken[token] += amount;
    }

    function _escrow(uint256 escrowId) private view returns (Escrow storage agreement) {
        agreement = escrows[escrowId];
        if (agreement.client == address(0)) revert InvalidMilestone(escrowId, 0);
    }

    function _milestone(uint256 escrowId, uint256 milestoneId) private view returns (Milestone storage milestone) {
        if (milestoneId >= _milestones[escrowId].length) {
            revert InvalidMilestone(escrowId, milestoneId);
        }
        milestone = _milestones[escrowId][milestoneId];
    }

    function _requireStatus(Milestone storage milestone, MilestoneStatus expected) private view {
        if (milestone.status != expected) revert InvalidState(milestone.status, expected);
    }
}
