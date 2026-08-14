# Architectural Decisions Summary

A short account of the choices made in this implementation and why, written
for reviewers rather than as marketing copy.

## Lock-and-release, not mint-and-burn

The vault locks tokens on deposit and pays them back out on release, rather
than burning on one side and minting a wrapped asset on the other. This
keeps the scope to a single, self-contained contract with no dependency on
a companion wrapped-token contract on another chain — appropriate for a
component-level assessment, though a real system would need to pick one
model deliberately based on tokenomics (lock-release needs pre-funded
liquidity per chain; mint-burn needs a canonical wrapped asset and its own
trust assumptions).

## Deterministic `depositId`, independent `messageId`

`depositId = keccak256(chainid, address(this), nonce, sender, token, amount)`
is derived entirely from on-chain state at lock time — no oracle or relayer
input is trusted for its construction, so it can't be spoofed or guessed
ahead of time by an attacker (the incrementing `depositNonce` prevents
collisions even for identical sender/token/amount tuples).

`messageId` is kept as a separate, opaque `bytes32` decided by whatever
sits above this contract (the bridge relayer / message-passing layer),
rather than being derived on-chain. This is deliberate: it decouples this
contract's replay protection from the specific format of whatever
cross-chain messaging protocol is layered on top, so the vault doesn't need
to know or care about that protocol's message structure.

Both are checked independently (`processedMessages[messageId]` and
`releasedDeposits[depositId]`) rather than relying on just one, so a
mistake in either layer above doesn't silently create a double-release —
see SECURITY.md §2.

## Two-role AccessControl split, not a single owner

`DEFAULT_ADMIN_ROLE` (token allow-listing, pausing, role management) and
`BRIDGE_ROLE` (the only role permitted to call `release`) are kept
separate rather than using a single `owner`. The intent is that in a real
deployment these would be held by different keys with different operational
profiles — admin actions are infrequent and can tolerate a slower,
higher-friction multisig/timelock process, while `BRIDGE_ROLE` needs to act
whenever a valid cross-chain message arrives. Separating them means a
compromise of one doesn't automatically hand over the other.

`tx.origin` is never used anywhere in the contract — all access checks go
through `msg.sender` via OpenZeppelin's `AccessControl`, which is the only
safe choice; `tx.origin` checks are trivially bypassed via a malicious
intermediate contract and are avoided entirely rather than "handled
carefully."

## Checks-effects-interactions plus `nonReentrant`, deliberately both

`release` writes `processedMessages[messageId] = true` and
`releasedDeposits[depositId] = true` *before* calling `safeTransfer`, so the
replay guards are already in place before any external call happens — this
alone stops a same-deposit double-release even without the reentrancy
guard. `nonReentrant` is added on top anyway, because CEI protects this
specific contract's own state but says nothing about *other* invariants a
reentrant call might violate (e.g. a second, otherwise-valid deposit being
released out of order, or future code changes that don't preserve strict
CEI). Belt-and-suspenders here is intentional, not redundant — the test
suite includes a case (`test_RevertWhen_ReentrantReleaseCall`) specifically
constructed so that CEI alone would *not* block the reentrant call, to prove
the guard is doing real work rather than being decorative.

## Pause halts value movement, not administration

`whenNotPaused` is applied to `lockTokens` and `release` only.
`setSupportedToken`, `pause`/`unpause`, and role administration remain
callable while paused. This is deliberate: an incident response often
requires the admin to keep acting (e.g. de-listing a compromised token,
revoking a compromised `BRIDGE_ROLE` key) precisely while the bridge is
halted. Pausing everything, including the ability to respond, would be
counterproductive.

## `SupportedTokens` allow-list instead of accepting any ERC-20

Both `lockTokens` and `release` require `SupportedTokens[token].isSupported`.
An explicit allow-list was chosen over accepting arbitrary tokens because
it gives the admin a lever to keep out tokens with known-hostile behavior
(fee-on-transfer, rebasing, malicious callbacks) — though note the current
implementation doesn't *enforce* good behavior on allow-listed tokens, it
only lets the admin choose not to list bad ones. See SECURITY.md §6 for
what's not yet enforced.

## What was deliberately left out (and why)

- **No signature/quorum verification for `BRIDGE_ROLE`.** Implementing a
  real M-of-N validator scheme or light-client proof verification is a
  substantial piece of infrastructure on its own, and the assessment scope
  was a single vault component, not a full trust-minimized bridge. This is
  called out explicitly as a limitation rather than quietly omitted — see
  SECURITY.md §6–7, which was written specifically to avoid overstating
  what a single-role bridge actually secures.
- **No rate limiting / value caps / timelock on release.** Same reasoning:
  real production mitigations for a compromised `BRIDGE_ROLE` key, but
  outside what "a small, secure, well-tested implementation" needs to
  demonstrate for this exercise.
- **No fee-on-transfer/rebasing token handling.** Rather than adding
  defensive balance-delta accounting for every possible token quirk (which
  adds real complexity for a case the allow-list is already meant to keep
  out), the limitation is documented in SECURITY.md §6.5 as an explicit
  trade-off rather than silently assumed away. (A dedicated test
  demonstrating the resulting accounting drift is a natural next addition
  but is not yet part of this test suite.)

The guiding principle throughout was the one stated in the brief: keep the
implementation small and correct, and be explicit about what it does and
doesn't guarantee, rather than adding surface area to *appear* more secure
than a single-vault, single-role component actually can be.