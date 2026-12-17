// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Test} from "forge-std/Test.sol";
import {MilestoneEscrow} from "../../src/MilestoneEscrow.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MilestoneEscrowHandler} from "./MilestoneEscrowHandler.sol";

contract MilestoneEscrowInvariantTest is StdInvariant, Test {
    MilestoneEscrow private escrow;
    MockERC20 private token;
    MilestoneEscrowHandler private handler;

    function setUp() public {
        escrow = new MilestoneEscrow(address(this));
        token = new MockERC20();
        handler = new MilestoneEscrowHandler(escrow, token);
        token.mint(address(handler), type(uint256).max);
        targetContract(address(handler));
    }

    function invariant_EscrowBalanceCoversLockedAndPending() public view {
        assertGe(
            token.balanceOf(address(escrow)),
            escrow.totalLockedByToken(address(token)) + escrow.totalPendingByToken(address(token))
        );
    }
}
