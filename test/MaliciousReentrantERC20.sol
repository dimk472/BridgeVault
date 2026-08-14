// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {BridgeVault} from "../src/BridgeVault.sol";

/// @notice ERC20 token that attempts to re-enter BridgeVault mid-transfer.
/// Used only to prove `nonReentrant` actually blocks reentrancy on
/// `lockTokens` and `release` — not a realistic token implementation.
contract MaliciousReentrantERC20 is ERC20 {
    BridgeVault public vault;

    bool public attackLockArmed;
    address public attackLockRecipient;

    bool public attackReleaseArmed;
    bytes32 public attackReleaseDepositId;
    bytes32 public attackReleaseMessageId;

    constructor(
        string memory name_,
        string memory symbol_
    ) ERC20(name_, symbol_) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setVault(BridgeVault _vault) external {
        vault = _vault;
    }

    /// @dev Arms a reentrant call into `lockTokens`, fired from inside
    /// `transferFrom` (i.e. mid-`lockTokens` on the vault side).
    function armLockReentry(address recipient) external {
        attackLockArmed = true;
        attackLockRecipient = recipient;
    }

    /// @dev Arms a reentrant call into `release`, fired from inside
    /// `transfer` (i.e. mid-`release` on the vault side).
    function armReleaseReentry(bytes32 depositId, bytes32 messageId) external {
        attackReleaseArmed = true;
        attackReleaseDepositId = depositId;
        attackReleaseMessageId = messageId;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public override returns (bool) {
        bool ok = super.transferFrom(from, to, amount);
        if (attackLockArmed) {
            attackLockArmed = false; // disarm so the nested call doesn't loop forever
            vault.lockTokens(address(this), amount, attackLockRecipient);
        }
        return ok;
    }

    function transfer(
        address to,
        uint256 amount
    ) public override returns (bool) {
        bool ok = super.transfer(to, amount);
        if (attackReleaseArmed) {
            attackReleaseArmed = false; // disarm so the nested call doesn't loop forever
            vault.release(attackReleaseDepositId, attackReleaseMessageId);
        }
        return ok;
    }
}
