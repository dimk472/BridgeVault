# BridgeVault

A minimal lock-and-release token bridge vault. Users lock ERC-20 tokens on
this contract via `lockTokens`; a trusted `BRIDGE_ROLE` holder later calls
`release` to pay out to the intended recipient, guarded by nonce-based
replay protection.

> **This is a reference/teaching implementation, not audited, not intended
> for mainnet use with real value.** See [SECURITY.md](./SECURITY.md) for
> the trust model and the list of things you'd need to add before treating
> this as production-grade bridge infrastructure.

## Contents

```
src/BridgeVault.sol      # the contract
test/BridgeVault.t.sol   # Foundry test suite
SECURITY.md              # trust model, architecture, limitations
```

## Requirements

- [Foundry](https://book.getfoundry.sh/getting-started/installation)
  (`forge`, `cast`, `anvil`)
- No API keys or network access needed — all tests run against Foundry's
  local EVM.

## Setup

```bash
git clone <this-repo>
cd bridge-vault
forge install                # pulls OpenZeppelin Contracts + forge-std
```

`remappings.txt` already maps:

```
@openzeppelin/=lib/openzeppelin-contracts/
forge-std/=lib/forge-std/src/
```

## Running the tests

```bash
forge test -vv
```

For gas reporting:

```bash
forge test --gas-report
```

For coverage:

```bash
forge coverage
```

## What the test suite covers

- **Access control** — `lockTokens` is permissionless but reverts for
  unsupported tokens; `release` and `setSupportedToken`/`pause`/`unpause`
  revert for callers without the correct role.
- **Replay protection** — a `messageId` cannot be used twice across
  `release` calls; a `depositId` cannot be released twice even under a
  different `messageId`.
- **Reentrancy** — a malicious ERC-20 with a transfer-hook callback cannot
  re-enter `lockTokens` or `release` to double-spend.
- **Pausability** — `lockTokens` and `release` both revert while paused;
  admin functions remain callable while paused.
- **Input validation** — zero amount, zero address token/recipient/sender,
  unsupported token, non-existent deposit ID, already-released deposit.
- **Bookkeeping correctness** — `depositNonce` increments per lock;
  `depositId` derivation is deterministic and collision-resistant across
  distinct chainid/contract/nonce/sender/token/amount tuples; vault token
  balance and `Deposit` struct state match expectations after lock/release.
- **Admin token management** — `setSupportedToken` correctly flips support
  status and rejects zero address / zero decimals / redundant-status calls.

## Deploying

This repo ships tests only, not a deployment script. A minimal one would
look like:

```solidity
// script/Deploy.s.sol
import {Script} from "forge-std/Script.sol";
import {BridgeVault} from "../src/BridgeVault.sol";

contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        BridgeVault vault = new BridgeVault();
        // vault.setSupportedToken(<token>, <decimals>, true);
        // vault.grantRole(vault.BRIDGE_ROLE(), <relayer/multisig address>);
        vm.stopBroadcast();
    }
}
```

Run with:

```bash
forge script script/Deploy.s.sol --rpc-url <RPC_URL> --broadcast --verify
```

**Before any real deployment**, read SECURITY.md in full — in particular,
note that `release` on its own does not verify a cross-chain event occurred;
you need a separate, authenticated way to populate/attest the destination
side's release data (see SECURITY.md §6, item 1).

## License

`UNLICENSED` (as declared in the contract's SPDX header) — replace with
your actual license before distributing.