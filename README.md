# TimeLockMerkleDropH01

Hour 01 of 24 in the cee.wtf Secret Santa (#simsanta) drop, *The Opening Bell: B > A in Latin, and the First Door Opens*.

The vault records one submission per index. A claim costs no protocol fee, mints nothing and moves no ETH. There is no protocol token, pool, pause, proxy, upgrade mechanism or administrative override.

## What a claim proves

**Anyone can claim any unused index during the window.** The specified verification rule passes the caller's raw `bytes32` leaf to [OpenZeppelin MerkleProof.verify](https://github.com/OpenZeppelin/openzeppelin-contracts/blob/v5.4.0/contracts/utils/cryptography/MerkleProof.sol#L42-L59). It hashes sorted sibling pairs up to the fixed root. With an empty proof the result is the leaf itself, so the public root verifies as a leaf. Neither the caller nor the index is checked against the leaf.

A proof can be reused at other indices or submitted by a different account. The first successful transaction for an index wins, including a transaction ordered ahead of the intended submission. Treat the record as a public receipt. Do not use it to determine allowlist eligibility, authorize payouts or establish who solved a puzzle. If exclusivity is required, review the design **before launch**. It would require a defined leaf encoding that the contract recomputes from the intended claimant and index, plus a tree built with that encoding.

## Sepolia launch

| Parameter | Fixed value |
| --- | --- |
| Chain | Sepolia, chain ID `11155111` |
| Application | `src/TimeLockMerkleDropH01.sol:TimeLockMerkleDropH01` |
| Constructor arguments and deployment value | None, 0 ETH |
| `owner()` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| `symbol()` and `totalSupply()` | `TLMD01` and `0` |
| `DROP_HOUR` | `1` |
| `UNLOCK_AT` | `1798653600` · 2026-12-30 18:00:00 UTC, inclusive |
| `EXPIRES_AT` | `1798740000` · 2026-12-31 18:00:00 UTC, exclusive for claims |
| `MERKLE_ROOT` | `0xb63505643141017e44aaae2c90ac6a857adfed5f5f2f0fc8f10414237bb3cf96` |

The launch service deploys one contract through the factory after review. The fixed owner address keeps ownership independent of the deploying account. Deployment makes no external calls and succeeds independently of the timestamp. Deploy before opening to make the full 86,400 seconds available. A late deployment never extends the deadline.

## After launch

- **Launch operator** — Verify the source and fixed values on Sepolia, then publish the confirmed address. There are no initialization calls, settings or required deposits.
- **Organizer** — Distribute the intended indices, leaves and sibling proofs. Check them with `verifyLeaf(leaf, proof)`, which is independent of time and claim state. Never put secrets in calldata.
- **Participants** — Check `isWindowOpen()` and `isClaimed(index)`, then submit `claim(index, leaf, proof)` with zero ETH. The inclusion block's timestamp controls the deadline. The checks run in the order `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed`, `InvalidProof`.
- **Indexers** — Read `DropClaimed` with indexed hour, index and claimant, plus the leaf and a uint64 Unix timestamp. The bitmap packs 256 indices per word. `claimRecord(index)` returns `(claimant, leaf, claimedAt)` or an all-zero tuple for an unused index. Records persist after expiry.
- **Owner** — Protect access to the fixed account. Its only power is `sweepAfterExpiry(to)` starting at `EXPIRES_AT`. Direct ETH transfers are optional and recoverable only by the owner. Choose a payable recipient other than the vault or zero address. An empty balance causes no call. A successful transfer sends the full balance and emits `Swept`. A rejected transfer reverts and can be retried. The reentrancy guard blocks nested sweeps. Later deposits can be swept again. Ownership cannot be transferred and there is no token recovery function.

## Build and test

Foundry pins solc 0.8.24, the Shanghai EVM, 200 optimizer runs and `bytecode_hash = "none"`. The four required Solidity files from [OpenZeppelin Contracts 5.4.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.4.0/contracts/utils) and their [MIT license](lib/openzeppelin-contracts/LICENSE) are vendored under `lib/openzeppelin-contracts`. With the compiler installed, the project needs no downloads, keys or RPC access.

```sh
forge build
forge fmt --check
FOUNDRY_FUZZ_SEED=0x667e0bd6bc2d1b8f283a901e3ea6da1d36e3a69e9f394c5a36044fc48df504ea forge test
```

The tests warp across both boundaries, exercise claim records and events, check error precedence and bitmap isolation, and cover owner permissions, failed transfers, retries and reentrancy. Fuzz tests vary deployment time, claim time, index, caller and balances. The supplied root has no accompanying tree or nonempty proof fixture. Positive claim tests use the actual root with the empty proof, and negative tests exercise a wrong leaf and an extra sibling. The tests do not validate the organizer's off-chain dataset.
