# TimeLockMerkleDropH10

Hour 10 of the cee.wtf Secret Santa (#simsanta) drop records one successful
submission per index on Sepolia. Claims move no assets. The vault has no token,
minting, fees, pause switch, proxy, upgrade path or settings to initialize.

**Eligibility warning.** The specified proof check takes a caller-supplied
`bytes32` leaf. OpenZeppelin accepts `leaf = MERKLE_ROOT` with an empty proof
because there are no siblings to hash. Anyone can therefore claim **any unused
index** during the window. The contract never derives the leaf from the caller
or index. A proof can be copied, used at other indices or submitted ahead of
someone else. The record establishes who submitted first. Never authorize a
reward or infer membership solely from this record. If the campaign needs
exclusive reservations, resolve the leaf format and caller/index binding
before launch.

## Deployment

| Parameter | Value |
| --- | --- |
| Network | Sepolia, chain ID `11155111` |
| Single application | `src/TimeLockMerkleDropH10.sol:TimeLockMerkleDropH10` |
| Constructor | No arguments, nonpayable, send 0 ETH |
| Fixed owner | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| Symbol and total supply | `TLMD10` and `0` |
| `DROP_HOUR` | `10` |
| `UNLOCK_AT` inclusive | `1798686000` · 2026-12-31 03:00:00 UTC |
| `EXPIRES_AT` exclusive for claims | `1798772400` · 2027-01-01 03:00:00 UTC |
| `MERKLE_ROOT` | `0xf4ebe276429b348f4b2eb4e5d3b7d809c5155843057b693f377181bce875988e` |

The constructor accepts deployment at any timestamp. The fixed 86,400-second
window never shifts, so a late deployment shortens or eliminates the time
available to claim. The owner is compiled into the contract independently of
the deploying factory. No linked libraries or external services are required.

## After launch

- **Launch operator** — IMD handles deployment and explorer verification.
  Confirm the published Sepolia address, bytecode, owner and constants before
  directing users to the vault. There are no setters or deployment scripts to run.
- **Campaign operator** — Publish the intended indices, leaf hashes and
  sibling paths. Verify any campaign-specific eligibility independently.
  `verifyLeaf(leaf, proof)` uses OpenZeppelin sorted-pair Keccak hashing at all
  times. Supply siblings in order from the leaf toward the root.
- **Claimants** — Check `isWindowOpen()` and `isClaimed(index)`, then call
  `claim(index, leaf, proof)` without ETH. The inclusion block timestamp
  controls acceptance. Checks run in order of `NotYetUnlocked`, `DropExpired`,
  `AlreadyClaimed`, then `InvalidProof`. Success sets a packed bitmap bit,
  saves `(msg.sender, leaf, uint64(block.timestamp))` in `claimRecord(index)`
  and emits `DropClaimed`. Unused records return all zeros.
- **Owner** — Safeguard the fixed owner account. It cannot be transferred or
  replaced. Plain ETH transfers are optional and create no refund or claim
  entitlement. From `EXPIRES_AT` onward, only the owner can call
  `sweepAfterExpiry(to)` to send the full balance to a payable recipient.
  Zero and vault addresses are rejected. An empty balance skips the transfer.
  A successful payment emits `Swept`. A rejected payment reverts and can be
  retried with another recipient. The sweep is reentrancy guarded and may be
  repeated for later deposits. There is no token recovery function.

## Build and tests

From the repository root with Foundry and the pinned compiler installed, run

```sh
forge build
FOUNDRY_FUZZ_SEED=0xe87a1983ae8daad8a592a59b0260d8ea7a74bf261820d7a81cac1a20fc04a8d8 forge test
forge fmt --check
```

The source targets Solidity `^0.8.24`. The default build pins `0.8.26` to
match the exact pragma of the protected launch tests, with Cancun, 200
optimizer runs and `bytecode_hash = "none"`. To check the application and
its own tests with the requested compiler, run `forge test --use 0.8.24`.
OpenZeppelin Contracts v5.4.0 (the four required Solidity files) and
forge-std v1.9.7 (test sources) are vendored with licenses under `lib/`.

Tests cover deployment across timestamps, both endpoints and their preceding
seconds, proof failures, replay, bitmap boundaries, event data, ETH custody,
authorization, recipient failure and owner reentry. Successful claims use
the root with an empty path. No campaign tree or valid nonempty proof was
supplied. Review the intended eligibility model and independently review the
contract before relying on it for anything of value.
