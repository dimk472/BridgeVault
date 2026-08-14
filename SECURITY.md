# SECURITY.md — BridgeVault

This document describes the trust model, protection mechanisms, and known
limitations of `BridgeVault.sol`. It is written for reviewers and integrators,
not end users. **This contract is a simplified reference implementation and
is not production-ready as-is** — see "Limitations" and "Before production"
below.

## 1. Trust assumptions

BridgeVault does not implement trust-minimized cross-chain messaging. It
relies entirely on two privileged roles:

- **`DEFAULT_ADMIN_ROLE`** — fully trusted. Can add/remove supported tokens
  (`setSupportedToken`), pause/unpause the contract, and grant or revoke
  `BRIDGE_ROLE` to any address (inherited from OpenZeppelin `AccessControl`).
  A compromised or malicious admin can strand funds (by de-listing a token),
  brick the bridge (pause indefinitely), or hand `BRIDGE_ROLE` to an attacker.
- **`BRIDGE_ROLE`** — fully trusted. This is meant to be held by an off-chain
  relayer, oracle, or validator set that watches for `TokensLocked` events on
  the source chain and calls `release` on the destination side. The contract
  performs **no independent verification** that a cross-chain event actually
  occurred — it only checks that `messageId` hasn't been used and that the
  referenced `depositId` exists and hasn't already been released. **Whoever
  holds `BRIDGE_ROLE` is implicitly trusted to only call `release` for
  deposits that legitimately occurred on the source chain.**

In short: this is a **federated / trusted-custodian bridge**, not a
trust-minimized one. Security reduces to "how well is the `BRIDGE_ROLE` key
protected" (ideally a multisig or MPC signer set, never a single EOA).

## 2. Replay-protection design

Two independent mappings prevent double-spends:

- `processedMessages[messageId]` — marks a given off-chain message as
  consumed. This is the primary replay guard and is meant to be unique per
  bridging event as defined by whatever off-chain messaging layer sits above
  this contract.
- `releasedDeposits[depositId]` — marks a given on-chain deposit record as
  paid out, independent of `messageId`. This stops the same deposit from
  being released twice even if two different `messageId`s were (incorrectly)
  associated with it.
- `depositId` itself is derived as
  `keccak256(chainid, address(this), nonce, sender, token, amount)`, so it is
  unique per chain, per contract instance, and per deposit (the incrementing
  `depositNonce` guarantees uniqueness even for identical sender/token/amount
  combos).

Both checks are effects applied via SSTORE **before** the external
`safeTransfer` call, so re-entrancy cannot be used to bypass either guard.

## 3. Access-control model

Built on OpenZeppelin `AccessControl`:

- `DEFAULT_ADMIN_ROLE`: token allow-listing, pause/unpause, role management.
- `BRIDGE_ROLE`: the only role permitted to call `release`.
- `lockTokens` is permissionless (any address can deposit an allow-listed
  token), gated only by `whenNotPaused`.

There is no timelock, no multisig requirement enforced *by the contract*,
and no on-chain governance — all of that has to be layered on by however the
roles are actually assigned (e.g., grant `BRIDGE_ROLE` to a Safe multisig,
not an EOA).

## 4. Reentrancy considerations

- Both `lockTokens` and `release` are `nonReentrant` (OpenZeppelin
  `ReentrancyGuard`).
- `release` follows checks-effects-interactions: `processedMessages` and
  `releasedDeposits` are both set **before** `safeTransfer` is called, so a
  malicious token with a transfer hook cannot re-enter and release twice.
- `lockTokens` writes the `Deposit` struct before calling
  `safeTransferFrom`, so a malicious/callback-enabled token cannot re-enter
  and create inconsistent state — though note it *can* still call back into
  `lockTokens` again as an entirely new, independent deposit; that's expected
  behavior, not a bug.

## 5. Emergency-pause design

- `pause()` / `unpause()` are admin-only and use OpenZeppelin `Pausable`.
- Both `lockTokens` and `release` respect `whenNotPaused`, so pausing halts
  new deposits and new releases simultaneously.
- Pausing does **not** block `setSupportedToken` or role administration —
  this is intentional, so admins can still respond to an incident (e.g.,
  de-list a compromised token) while the bridge is halted.
- There is no automatic/algorithmic pause (e.g., volume-based circuit
  breaker) — pausing is entirely manual and depends on the admin noticing a
  problem.

## 6. Important limitations of this simplified architecture

These are not implementation bugs so much as things a "real" bridge needs
that this reference contract deliberately leaves out:

1. **`release` reads from this contract's own `deposits` mapping, which is
   only ever populated by `lockTokens` on the same contract.** As written,
   a deposit locked on chain A has no automated, verifiable way to make its
   `Deposit` data appear in `deposits` on chain B's `BridgeVault` instance.
   In a real deployment you need a separate mechanism — a relayer that
   submits proof of the source-chain lock (light client, oracle attestation,
   optimistic fraud-proof window, ZK proof, etc.) — that populates or
   otherwise authenticates the destination-side release parameters. This
   contract does not include that piece; it only implements the vault
   bookkeeping and the replay-safe payout primitive.
2. **No signature/quorum verification.** `BRIDGE_ROLE` is a single
   AccessControl role — the contract has no concept of "N-of-M validators
   agreed this message is valid." If `BRIDGE_ROLE` is assigned to a single
   key, that key is a single point of failure for the entire locked-value
   pool.
3. **No rate limiting or value caps.** A compromised `BRIDGE_ROLE` (or a
   valid but buggy off-chain relayer) can drain the full balance of any
   supported token in one transaction per existing deposit, with no
   per-transaction/per-day ceiling and no delay window to react.
4. **`decimals` is stored but never used or validated.** `SupportedToken.decimals`
   is not checked against the token's actual `decimals()`, and isn't used in
   any amount calculation — it's informational only in this version. Don't
   rely on it for correctness; if you need decimal normalization, validate
   and use it explicitly.
5. **No handling of fee-on-transfer or rebasing tokens.** `lockTokens`
   trusts that `amount` sent equals `amount` received; deflationary/fee
   tokens will cause accounting drift (the vault will record more than it
   actually holds for that deposit).
6. **No native ETH support** — ERC-20 only.
7. **`setSupportedToken` has a mild usability quirk**, not a security hole:
   it reverts if you call it with `_supported` equal to the token's current
   status, which means you cannot update `decimals` for an already-supported
   token without first removing support (`false`) and re-adding it (`true`).
   Fine for a v1, but worth knowing before you build tooling around it.
8. **No upgradability, no timelock on admin actions, no monitoring hooks
   in-contract.**

## 7. What we'd add before using this in production

- Replace single-key `BRIDGE_ROLE` trust with either (a) an M-of-N validator
  signature scheme verified on-chain (EIP-712 signed attestations from a
  known validator set) or (b) a light-client / ZK-proof–based verification
  of the source-chain lock event, so `release` is triggered by *cryptographic
  proof* rather than a role check.
- A genuine cross-chain message-passing layer (or integration with an
  existing one — LayerZero, Axelar, Hyperlane, CCIP, etc.) so the
  destination contract can authenticate that a lock actually happened on
  the source chain, instead of relying on its own local `deposits` mapping.
- Per-token and global rate limits / daily caps, plus an automatic circuit
  breaker that pauses on anomalous outflow volume.
- A timelock + veto window on large releases and on all admin actions
  (role grants, token allow-listing changes).
- `DEFAULT_ADMIN_ROLE` and `BRIDGE_ROLE` held by multisig/MPC wallets, never
  EOAs; role-grant events actively monitored.
- Explicit fee-on-transfer/rebasing token handling (measure balance
  before/after transfer, or simply disallow non-standard tokens via
  allow-list policy — the allow-list already exists, just enforce it more
  strictly).
- Independent security audit(s) and a public bug bounty before mainnet
  deployment with real value, plus continuous monitoring/alerting on
  `TokensLocked`/`TokensReleased` volume and role-change events.