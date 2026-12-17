// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MilestoneEscrow} from "../../src/MilestoneEscrow.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract MilestoneEscrowHandler {
    MilestoneEscrow public immutable escrow;
    MockERC20 public immutable token;
    uint256[] public escrowIds;

    constructor(MilestoneEscrow escrow_, MockERC20 token_) {
        escrow = escrow_;
        token = token_;
        token_.approve(address(escrow_), type(uint256).max);
    }

    function create(uint96 amount) external {
        if (amount == 0) amount = 1;
        uint96[] memory amounts = new uint96[](1);
        amounts[0] = amount;
        uint256 id = escrow.createEscrow(address(this), address(this), address(token), amounts, 1 days, 500);
        escrowIds.push(id);
    }

    function fund(uint256 seed) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        try escrow.fundMilestone(id, 0) {} catch {}
    }

    function submit(uint256 seed) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        try escrow.submitDeliverable(id, 0, bytes32(seed)) {} catch {}
    }

    function approve(uint256 seed) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        try escrow.approveMilestone(id, 0) {} catch {}
    }

    function dispute(uint256 seed) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        try escrow.raiseDispute(id, 0) {} catch {}
    }

    function resolve(uint256 seed, uint16 shareBps) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        shareBps = uint16(uint256(shareBps) % 10_001);
        try escrow.resolveDispute(id, 0, shareBps) {} catch {}
    }

    function cancel(uint256 seed) external {
        if (escrowIds.length == 0) return;
        uint256 id = escrowIds[seed % escrowIds.length];
        try escrow.cancelMilestone(id, 0) {} catch {}
    }

    function withdraw() external {
        try escrow.withdraw(address(token)) {} catch {}
    }

    function escrowCount() external view returns (uint256) {
        return escrowIds.length;
    }
}
