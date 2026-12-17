// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MilestoneEscrow} from "../src/MilestoneEscrow.sol";
import {IMilestoneEscrow} from "../src/interfaces/IMilestoneEscrow.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockERC1271Wallet} from "./mocks/MockERC1271Wallet.sol";

contract MilestoneEscrowTest is Test {
    uint256 private constant CLIENT_KEY = 0xA11CE;
    uint256 private constant WALLET_OWNER_KEY = 0xB0B;
    address private client;
    address private contractor = address(0xCAFE);
    address private arbitrator = address(0xA4B);
    address private relayer = address(0xFEE);

    MilestoneEscrow private escrow;
    MockERC20 private token;

    function setUp() public {
        client = vm.addr(CLIENT_KEY);
        escrow = new MilestoneEscrow(address(this));
        token = new MockERC20();
        token.mint(client, 1_000_000 ether);
        vm.prank(client);
        token.approve(address(escrow), type(uint256).max);
    }

    function testCreateFundSubmitApproveAndWithdraw() public {
        uint256 id = _create(client, 100 ether, 0);
        _fund(client, id);
        _submit(id, 0);

        vm.prank(client);
        escrow.approveMilestone(id, 0);

        assertEq(escrow.totalLockedByToken(address(token)), 0);
        assertEq(escrow.totalPendingByToken(address(token)), 100 ether);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), 100 ether);
        assertEq(uint8(escrow.getMilestone(id, 0).status), uint8(IMilestoneEscrow.MilestoneStatus.APPROVED));

        vm.prank(contractor);
        escrow.withdraw(address(token));
        assertEq(token.balanceOf(contractor), 100 ether);
        assertEq(escrow.totalPendingByToken(address(token)), 0);
    }

    function testApproveWithEip712SignatureAndPreventReplay() public {
        uint256 id = _create(client, 100 ether, 0);
        _fund(client, id);
        _submit(id, 0);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory signature = _signApproval(CLIENT_KEY, id, 0, deadline);

        vm.prank(relayer);
        escrow.approveWithSignature(id, 0, deadline, signature);
        assertEq(escrow.nonces(client), 1);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), 100 ether);

        vm.expectRevert(IMilestoneEscrow.InvalidSignature.selector);
        vm.prank(relayer);
        escrow.approveWithSignature(id, 0, deadline, signature);
    }

    function testApproveWithErc1271Signature() public {
        address walletOwner = vm.addr(WALLET_OWNER_KEY);
        MockERC1271Wallet wallet = new MockERC1271Wallet(walletOwner);
        uint96[] memory amounts = _amounts(40 ether);
        vm.prank(walletOwner);
        uint256 id = abi.decode(
            wallet.execute(
                address(escrow),
                abi.encodeCall(
                    escrow.createEscrow, (contractor, arbitrator, address(token), amounts, uint48(1 days), uint16(0))
                )
            ),
            (uint256)
        );

        token.mint(address(wallet), 40 ether);
        vm.prank(walletOwner);
        wallet.execute(address(token), abi.encodeCall(token.approve, (address(escrow), type(uint256).max)));
        vm.prank(walletOwner);
        wallet.execute(address(escrow), abi.encodeCall(escrow.fundMilestone, (id, 0)));
        _submit(id, 0);

        uint256 deadline = block.timestamp + 1 days;
        bytes memory signature = _signApproval(WALLET_OWNER_KEY, id, 0, deadline);
        vm.prank(relayer);
        escrow.approveWithSignature(id, 0, deadline, signature);

        assertEq(escrow.nonces(address(wallet)), 1);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), 40 ether);
    }

    function testSignatureDeadlineAndWrongSignerRevert() public {
        uint256 id = _create(client, 10 ether, 0);
        _fund(client, id);
        _submit(id, 0);
        uint256 deadline = block.timestamp;
        bytes memory signature = _signApproval(CLIENT_KEY, id, 0, deadline);

        vm.warp(deadline + 1);
        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.SignatureExpired.selector, deadline));
        escrow.approveWithSignature(id, 0, deadline, signature);

        vm.expectRevert(IMilestoneEscrow.InvalidSignature.selector);
        escrow.approveWithSignature(id, 0, block.timestamp + 1 days, hex"1234");
    }

    function testTimeoutClaimRequiresStrictlyElapsedReviewWindow() public {
        uint256 id = _create(client, 30 ether, 0);
        _fund(client, id);
        _submit(id, 0);
        IMilestoneEscrow.Milestone memory milestone = escrow.getMilestone(id, 0);
        uint256 eligibleAt = uint256(milestone.submittedAt) + milestone.reviewWindow;

        vm.warp(eligibleAt);
        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.ReviewPeriodNotElapsed.selector, eligibleAt));
        vm.prank(contractor);
        escrow.claimAfterTimeout(id, 0);

        vm.warp(eligibleAt + 1);
        vm.prank(contractor);
        escrow.claimAfterTimeout(id, 0);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), 30 ether);
    }

    function testDisputeSplitAccountsForFeeAndRounding() public {
        uint256 id = _create(client, 101, 333);
        _fund(client, id);
        _submit(id, 0);
        vm.prank(client);
        escrow.raiseDispute(id, 0);
        vm.prank(arbitrator);
        escrow.resolveDispute(id, 0, 5_000);

        uint256 fee = uint256(101) * 333 / 10_000;
        uint256 contractorShare = (101 - fee) * 5_000 / 10_000;
        uint256 clientShare = 101 - fee - contractorShare;
        assertEq(escrow.pendingWithdrawals(address(token), arbitrator), fee);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), contractorShare);
        assertEq(escrow.pendingWithdrawals(address(token), client), clientShare);
        assertEq(escrow.totalLockedByToken(address(token)), 0);
        assertEq(escrow.totalPendingByToken(address(token)), 101);
    }

    function testDisputeAcceptsFundedMilestoneWithoutSubmission() public {
        uint256 id = _create(client, 25 ether, 0);
        _fund(client, id);
        vm.prank(contractor);
        escrow.raiseDispute(id, 0);
        vm.prank(arbitrator);
        escrow.resolveDispute(id, 0, 0);
        assertEq(escrow.pendingWithdrawals(address(token), client), 25 ether);
    }

    function testFundedCancellationRequiresBothParties() public {
        uint256 id = _create(client, 20 ether, 0);
        _fund(client, id);

        vm.prank(client);
        escrow.cancelMilestone(id, 0);
        assertEq(escrow.totalLockedByToken(address(token)), 20 ether);
        assertEq(escrow.pendingWithdrawals(address(token), client), 0);

        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.Unauthorized.selector, client));
        vm.prank(client);
        escrow.cancelMilestone(id, 0);

        vm.prank(contractor);
        escrow.cancelMilestone(id, 0);
        assertEq(escrow.pendingWithdrawals(address(token), client), 20 ether);
        assertEq(escrow.totalLockedByToken(address(token)), 0);
    }

    function testUnfundedCancellationAndPausedWithdrawals() public {
        uint256 id = _create(client, 20 ether, 0);
        vm.prank(client);
        escrow.cancelMilestone(id, 0);
        assertEq(uint8(escrow.getMilestone(id, 0).status), uint8(IMilestoneEscrow.MilestoneStatus.CANCELLED));

        uint256 secondId = _create(client, 10 ether, 0);
        _fund(client, secondId);
        _submit(secondId, 0);
        vm.prank(client);
        escrow.approveMilestone(secondId, 0);
        escrow.pause();

        vm.expectRevert();
        _create(client, 1 ether, 0);
        vm.prank(contractor);
        escrow.withdraw(address(token));
        assertEq(token.balanceOf(contractor), 10 ether);
    }

    function testOnlyClientCanFundAndOnlyArbitratorCanResolve() public {
        uint256 id = _create(client, 10 ether, 0);
        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.Unauthorized.selector, contractor));
        vm.prank(contractor);
        escrow.fundMilestone(id, 0);

        _fund(client, id);
        vm.prank(contractor);
        escrow.raiseDispute(id, 0);
        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.Unauthorized.selector, client));
        vm.prank(client);
        escrow.resolveDispute(id, 0, 5_000);
    }

    function testInvalidInputsAndTransitionsRevert() public {
        uint96[] memory amounts = _amounts(1 ether);
        vm.expectRevert(IMilestoneEscrow.ZeroAddress.selector);
        escrow.createEscrow(address(0), arbitrator, address(token), amounts, 1 days, 0);
        vm.expectRevert(IMilestoneEscrow.EmptyMilestones.selector);
        escrow.createEscrow(contractor, arbitrator, address(token), new uint96[](0), 1 days, 0);
        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.InvalidArbitratorFee.selector, 1_001));
        escrow.createEscrow(contractor, arbitrator, address(token), amounts, 1 days, 1_001);

        uint256 id = _create(client, 1 ether, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                IMilestoneEscrow.InvalidState.selector,
                IMilestoneEscrow.MilestoneStatus.CREATED,
                IMilestoneEscrow.MilestoneStatus.SUBMITTED
            )
        );
        vm.prank(client);
        escrow.approveMilestone(id, 0);

        vm.expectRevert(abi.encodeWithSelector(IMilestoneEscrow.InvalidMilestone.selector, id, 1));
        escrow.getMilestone(id, 1);
    }

    function testPauseBlocksFundingAndOnlyOwnerCanControlPause() public {
        uint256 id = _create(client, 10 ether, 0);
        escrow.pause();
        vm.expectRevert();
        vm.prank(client);
        escrow.fundMilestone(id, 0);

        vm.expectRevert();
        vm.prank(relayer);
        escrow.unpause();
        escrow.unpause();
        _fund(client, id);
    }

    function testFuzzArbitraryMilestoneAmounts(uint96 amount) public {
        vm.assume(amount > 0);
        token.mint(client, amount);
        uint256 id = _create(client, amount, 0);
        _fund(client, id);
        _submit(id, 0);
        vm.prank(client);
        escrow.approveMilestone(id, 0);

        assertEq(escrow.pendingWithdrawals(address(token), contractor), amount);
        assertEq(token.balanceOf(address(escrow)), amount);
        assertEq(
            token.balanceOf(address(escrow)),
            escrow.totalLockedByToken(address(token)) + escrow.totalPendingByToken(address(token))
        );
    }

    function testFuzzArbitratorSplit(uint96 amount, uint16 shareBps) public {
        vm.assume(amount > 0);
        shareBps = uint16(bound(shareBps, 0, 10_000));
        token.mint(client, amount);
        uint256 id = _create(client, amount, 1_000);
        _fund(client, id);
        vm.prank(contractor);
        escrow.raiseDispute(id, 0);
        vm.prank(arbitrator);
        escrow.resolveDispute(id, 0, shareBps);

        uint256 fee = uint256(amount) / 10;
        uint256 distributable = uint256(amount) - fee;
        uint256 contractorAmount = distributable * shareBps / 10_000;
        uint256 clientAmount = distributable - contractorAmount;
        assertEq(escrow.pendingWithdrawals(address(token), arbitrator), fee);
        assertEq(escrow.pendingWithdrawals(address(token), contractor), contractorAmount);
        assertEq(escrow.pendingWithdrawals(address(token), client), clientAmount);
        assertEq(escrow.totalPendingByToken(address(token)), uint256(amount));
    }

    function testWithdrawRejectsEmptyCredit() public {
        vm.expectRevert(IMilestoneEscrow.NothingToWithdraw.selector);
        vm.prank(client);
        escrow.withdraw(address(token));
    }

    function _create(address clientAddress, uint96 amount, uint16 feeBps) private returns (uint256 id) {
        uint96[] memory amounts = _amounts(amount);
        vm.prank(clientAddress);
        id = escrow.createEscrow(contractor, arbitrator, address(token), amounts, uint48(1 days), feeBps);
    }

    function _amounts(uint96 amount) private pure returns (uint96[] memory amounts) {
        amounts = new uint96[](1);
        amounts[0] = amount;
    }

    function _fund(address clientAddress, uint256 id) private {
        vm.prank(clientAddress);
        escrow.fundMilestone(id, 0);
    }

    function _submit(uint256 id, uint256 milestoneId) private {
        vm.prank(contractor);
        escrow.submitDeliverable(id, milestoneId, keccak256("deliverable"));
    }

    function _signApproval(uint256 privateKey, uint256 id, uint256 nonce, uint256 deadline)
        private
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(abi.encode(escrow.APPROVAL_TYPEHASH(), id, uint256(0), nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", _domainSeparator(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function _domainSeparator() private view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("MilestoneEscrow"),
                keccak256("1"),
                block.chainid,
                address(escrow)
            )
        );
    }
}
