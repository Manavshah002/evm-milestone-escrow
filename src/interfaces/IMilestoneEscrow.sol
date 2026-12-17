// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IMilestoneEscrow {
    enum MilestoneStatus {
        CREATED,
        FUNDED,
        SUBMITTED,
        APPROVED,
        DISPUTED,
        RESOLVED,
        CANCELLED
    }

    struct Milestone {
        uint96 amount;
        uint48 reviewWindow;
        uint48 submittedAt;
        MilestoneStatus status;
        uint8 cancellationRequester;
        bytes32 deliverableHash;
    }

    struct Escrow {
        address client;
        address contractor;
        address arbitrator;
        address token;
        uint16 arbitratorFeeBps;
    }

    error ZeroAddress();
    error EmptyMilestones();
    error InvalidArbitratorFee(uint16 feeBps);
    error InvalidMilestone(uint256 escrowId, uint256 milestoneId);
    error InvalidState(MilestoneStatus current, MilestoneStatus expected);
    error Unauthorized(address caller);
    error InvalidSignature();
    error SignatureExpired(uint256 deadline);
    error ReviewPeriodNotElapsed(uint256 eligibleAt);
    error InvalidShare(uint16 shareBps);
    error InvalidTokenAmount(uint256 expected, uint256 received);
    error TimestampOverflow();
    error NothingToWithdraw();

    event EscrowCreated(
        uint256 indexed escrowId,
        address indexed client,
        address indexed contractor,
        address arbitrator,
        address token,
        uint256 milestoneCount
    );
    event MilestoneFunded(uint256 indexed escrowId, uint256 indexed milestoneId, uint96 amount);
    event DeliverableSubmitted(
        uint256 indexed escrowId, uint256 indexed milestoneId, bytes32 deliverableHash, uint48 submittedAt
    );
    event MilestoneApproved(uint256 indexed escrowId, uint256 indexed milestoneId);
    event DisputeRaised(uint256 indexed escrowId, uint256 indexed milestoneId, address indexed raisedBy);
    event DisputeResolved(
        uint256 indexed escrowId,
        uint256 indexed milestoneId,
        uint96 contractorAmount,
        uint96 clientAmount,
        uint96 arbitratorAmount
    );
    event CancellationRequested(uint256 indexed escrowId, uint256 indexed milestoneId, address indexed requestedBy);
    event MilestoneCancelled(uint256 indexed escrowId, uint256 indexed milestoneId);
    event Withdrawal(address indexed account, address indexed token, uint256 amount);

    function createEscrow(
        address contractor,
        address arbitrator,
        address token,
        uint96[] calldata milestoneAmounts,
        uint48 reviewWindow,
        uint16 arbitratorFeeBps
    ) external returns (uint256 escrowId);

    function fundMilestone(uint256 escrowId, uint256 milestoneId) external;
    function submitDeliverable(uint256 escrowId, uint256 milestoneId, bytes32 deliverableHash) external;
    function approveMilestone(uint256 escrowId, uint256 milestoneId) external;
    function approveWithSignature(uint256 escrowId, uint256 milestoneId, uint256 deadline, bytes calldata signature)
        external;
    function claimAfterTimeout(uint256 escrowId, uint256 milestoneId) external;
    function raiseDispute(uint256 escrowId, uint256 milestoneId) external;
    function resolveDispute(uint256 escrowId, uint256 milestoneId, uint16 contractorShareBps) external;
    function cancelMilestone(uint256 escrowId, uint256 milestoneId) external;
    function withdraw(address token) external;
}
