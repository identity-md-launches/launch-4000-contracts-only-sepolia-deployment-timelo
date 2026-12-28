# TimeLockMerkleDropH10

Hour 10 of the cee.wtf Secret Santa (#simsanta) drop records one successful
submission per index on Sepolia. Claims move no assets. The vault has no token,
minting, fees, pause switch, proxy, upgrade path or settings to initialize.

**Eligibility warning.** The specified proof check takes a caller-supplied
`bytes32` leaf and verifies it against `MERKLE_ROOT` with OpenZeppelin
`MerkleProof.verify`. `claim` requires at least one sibling. Without one the
check is only `leaf == MERKLE_ROOT`, a public value, so `claim` reverts
`InvalidProof` for an empty proof whatever the leaf. `verifyLeaf` stays the
plain OpenZeppelin check and still returns `true` for the root with an empty
proof. Two limits remain, because the brief gives no leaf format to enforce.

- The contract never derives the leaf from the caller or index. Once a valid
  `(leaf, proof)` is public (in the mempool, in an earlier claim or in a
  published list), anyone can submit it first, or reuse it at any other unused
  index. A node on a published path also verifies as a leaf with the rest of
  that path.
- The record therefore establishes who submitted a valid path first, not who
  was eligible. Never authorize a reward or infer membership solely from this
  record. If the campaign needs exclusive reservations, the leaf format and
  caller/index binding must be resolved and built in before launch.

**Tree size assumption.** The Hour 10 tree behind `MERKLE_ROOT` must have at
least two leaves. If it has exactly one, that leaf is the root, its proof is
empty and no claim can ever succeed. The campaign operator must confirm this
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
  `AlreadyClaimed`, then `InvalidProof` (an empty proof or a path that does
  not reach `MERKLE_ROOT`). Success sets a packed bitmap bit,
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
seconds, proof failures (empty, tampered, truncated, extended and foreign
paths), duplicate claims, bitmap boundaries, event data, ETH custody,
authorization, recipient failure and owner reentry. They also assert the two
limits above as known behaviour. No campaign tree was supplied, so no test
holds a nonempty proof for the shipped root. Successful claims run against an
eight-leaf sorted-pair tree. `test/utils/TreeDrop.sol` deploys the real
contract and swaps only the 32 bytes of the root constant in its runtime code
with `vm.etch`, so `claim` executes exactly as built. Rejections of the root
with an empty proof run against the shipped root as well. Review the intended
eligibility model and independently review the contract before relying on it
for anything of value.
