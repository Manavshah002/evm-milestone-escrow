# EVM Milestone Escrow

A domain-agnostic ERC-20 escrow protocol that locks independently funded milestone tranches, supports client approval or review-window expiry, and delegates disputed tranches to a named arbitrator.

## State machine

```mermaid
stateDiagram-v2
    [*] --> CREATED
    CREATED --> FUNDED: client funds
    CREATED --> CANCELLED: client cancels
    FUNDED --> SUBMITTED: contractor submits
    FUNDED --> DISPUTED: either party disputes
    FUNDED --> CANCELLED: both parties consent
    SUBMITTED --> APPROVED: client approves / signature / timeout
    SUBMITTED --> DISPUTED: either party disputes
    DISPUTED --> RESOLVED: arbitrator resolves
```

`APPROVED`, `RESOLVED`, and `CANCELLED` are terminal. Each milestone has its own lifecycle and accounting; funding one milestone does not fund or alter another.

## Security model

- **Pull payments and CEI:** approvals, timeout claims, arbitration decisions, and mutual cancellation only update credits. `withdraw(token)` zeroes the caller's credit and reduces aggregate pending accounting before calling the token.
- **Solvency accounting:** `totalLockedByToken` tracks unsettled funded tranches; `totalPendingByToken` tracks all withdrawal credits. Exact balance-delta checking at funding rejects fee-on-transfer tokens.
- **Approval signatures:** EIP-712 binds the escrow, milestone, deadline, and a per-client monotonically increasing nonce. OpenZeppelin `SignatureChecker` supports EOAs and ERC-1271 wallets. Any relayer may submit a valid approval.
- **Arbitration:** the configured arbitrator decides the contractor share of the post-fee amount. The arbitrator fee is capped at 10%; integer division dust remains allocated to the client/contractor split so the total always balances.
- **Emergency pause:** the owner can pause only agreement creation and funding. Withdrawals and settlement actions stay available while paused.
- **Trust assumptions:** clients and contractors must agree on off-chain deliverable interpretation and arbitrator selection. The contract does not validate token quality, deliverables, or arbitrator conduct. Use a standard, non-rebasing ERC-20.

## Layout

- `src/MilestoneEscrow.sol` — protocol implementation.
- `src/interfaces/IMilestoneEscrow.sol` — typed API, events, errors, and data structures.
- `test/` — unit, signature, fuzz, and stateful invariant tests.
- `script/DeployMilestoneEscrow.s.sol` — environment-configured deployment.

## Requirements and setup

Install [Foundry](https://book.getfoundry.sh/getting-started/installation), then from this repository root:

```sh
forge install OpenZeppelin/openzeppelin-contracts --no-commit
forge install foundry-rs/forge-std --no-commit
forge fmt
forge build
forge test -vvv
```

The CI workflow runs formatting, build, and the complete test suite. Fuzz testing is configured for 512 runs; invariant testing uses 128 runs at depth 64.

## Deployment

Set the owner address and broadcast with Foundry:

```sh
export ESCROW_OWNER=0x...
forge script script/DeployMilestoneEscrow.s.sol:DeployMilestoneEscrow \
  --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --broadcast
```

Never commit deployment keys or `.env` files.
