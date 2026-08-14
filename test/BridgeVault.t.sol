// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {BridgeVault} from "../src/BridgeVault.sol";
import {MockERC20} from "./MockERC20.sol";
import {MaliciousReentrantERC20} from "./MaliciousReentrantERC20.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract BridgeVaultTest is Test {
    BridgeVault internal vault;
    MockERC20 internal token;
    MockERC20 internal otherToken;

    address internal admin = makeAddr("admin");
    address internal bridge = makeAddr("bridge");
    address internal user = makeAddr("user");
    address internal recipient = makeAddr("recipient");
    address internal stranger = makeAddr("stranger");

    bytes32 internal BRIDGE_ROLE;
    bytes32 internal DEFAULT_ADMIN_ROLE;

    uint8 internal constant DECIMALS = 18;
    uint256 internal constant AMOUNT = 100 ether;

    event TokensLocked(
        bytes32 indexed depositId,
        address indexed sender,
        address indexed token,
        uint256 amount
    );

    event SupportedTokenUpdated(
        address indexed token,
        uint8 decimals,
        bool supported
    );

    event TokensReleased(
        bytes32 indexed messageId,
        address indexed recipient,
        address indexed token,
        uint256 amount
    );

    function setUp() public {
        vm.startPrank(admin);
        vault = new BridgeVault();
        BRIDGE_ROLE = vault.BRIDGE_ROLE();
        DEFAULT_ADMIN_ROLE = vault.DEFAULT_ADMIN_ROLE();

        vault.grantRole(BRIDGE_ROLE, bridge);
        vm.stopPrank();

        token = new MockERC20("Mock Token", "MOCK");
        otherToken = new MockERC20("Other Token", "OTH");

        vm.prank(admin);
        vault.setSupportedToken(address(token), DECIMALS, true);

        token.mint(user, 1_000 ether);
        vm.prank(user);
        token.approve(address(vault), type(uint256).max);
    }

    // ---------------------------------------------------------------
    // helpers
    // ---------------------------------------------------------------

    function _computeDepositId(
        uint256 nonce,
        address sender,
        address tokenAddr,
        uint256 amount
    ) internal view returns (bytes32) {
        return
            keccak256(
                abi.encode(
                    block.chainid,
                    address(vault),
                    nonce,
                    sender,
                    tokenAddr,
                    amount
                )
            );
    }

    function _lockAsUser() internal returns (bytes32 depositId) {
        uint256 nonce = vault.depositNonce();
        depositId = _computeDepositId(nonce, user, address(token), AMOUNT);
        vm.prank(user);
        vault.lockTokens(address(token), AMOUNT, recipient);
    }

    // ---------------------------------------------------------------
    // constructor
    // ---------------------------------------------------------------

    function test_ConstructorGrantsAdminRole() public view {
        assertTrue(vault.hasRole(DEFAULT_ADMIN_ROLE, admin));
    }

    // ---------------------------------------------------------------
    // pause / unpause
    // ---------------------------------------------------------------

    function test_AdminCanPause() public {
        vm.prank(admin);
        vault.pause();
        assertTrue(vault.paused());
    }

    function test_RevertWhen_NonAdminPauses() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.pause();
    }

    function test_AdminCanUnpause() public {
        vm.startPrank(admin);
        vault.pause();
        vault.unpause();
        vm.stopPrank();
        assertFalse(vault.paused());
    }

    function test_RevertWhen_NonAdminUnpauses() public {
        vm.prank(admin);
        vault.pause();

        vm.prank(stranger);
        vm.expectRevert();
        vault.unpause();
    }

    // ---------------------------------------------------------------
    // setSupportedToken
    // ---------------------------------------------------------------

    function test_RevertWhen_NonAdminSetsSupportedToken() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.setSupportedToken(address(otherToken), 18, true);
    }

    function test_RevertWhen_TokenAddressIsZero() public {
        vm.prank(admin);
        vm.expectRevert(BridgeVault.InvalidTokenAddress.selector);
        vault.setSupportedToken(address(0), 18, true);
    }

    function test_RevertWhen_DecimalsIsZero() public {
        vm.prank(admin);
        vm.expectRevert(BridgeVault.InvalidDecimals.selector);
        vault.setSupportedToken(address(otherToken), 0, true);
    }

    function test_RevertWhen_SupportedFlagUnchanged() public {
        // token is already supported (true) from setUp
        vm.prank(admin);
        vm.expectRevert(BridgeVault.InvalidTokenAddress.selector);
        vault.setSupportedToken(address(token), DECIMALS, true);
    }

    function test_AddSupportedToken() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit SupportedTokenUpdated(address(otherToken), 6, true);

        vm.prank(admin);
        vault.setSupportedToken(address(otherToken), 6, true);

        (, uint8 dec, bool supported) = vault.SupportedTokens(
            address(otherToken)
        );
        assertEq(dec, 6);
        assertTrue(supported);
    }

    function test_RemoveSupportedToken() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit SupportedTokenUpdated(address(token), DECIMALS, false);

        vm.prank(admin);
        vault.setSupportedToken(address(token), DECIMALS, false);

        (, , bool supported) = vault.SupportedTokens(address(token));
        assertFalse(supported);
    }

    // ---------------------------------------------------------------
    // lockTokens
    // ---------------------------------------------------------------

    function test_RevertWhen_LockAmountIsZero() public {
        vm.prank(user);
        vm.expectRevert(BridgeVault.AmountisZero.selector);
        vault.lockTokens(address(token), 0, recipient);
    }

    function test_RevertWhen_LockTokenIsZeroAddress() public {
        vm.prank(user);
        vm.expectRevert(BridgeVault.InvalidTokenAddress.selector);
        vault.lockTokens(address(0), AMOUNT, recipient);
    }

    function test_RevertWhen_LockRecipientIsZeroAddress() public {
        vm.prank(user);
        vm.expectRevert(BridgeVault.InvalidRecipient.selector);
        vault.lockTokens(address(token), AMOUNT, address(0));
    }

    function test_RevertWhen_LockTokenNotSupported() public {
        vm.prank(user);
        vm.expectRevert(BridgeVault.TokenNotSupported.selector);
        vault.lockTokens(address(otherToken), AMOUNT, recipient);
    }

    function test_RevertWhen_LockWhilePaused() public {
        vm.prank(admin);
        vault.pause();

        vm.prank(user);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.lockTokens(address(token), AMOUNT, recipient);
    }

    function test_LockTokensSuccess() public {
        uint256 nonceBefore = vault.depositNonce();
        bytes32 expectedId = _computeDepositId(
            nonceBefore,
            user,
            address(token),
            AMOUNT
        );

        uint256 vaultBalBefore = token.balanceOf(address(vault));
        uint256 userBalBefore = token.balanceOf(user);

        vm.expectEmit(true, true, true, true, address(vault));
        emit TokensLocked(expectedId, user, address(token), AMOUNT);

        vm.prank(user);
        vault.lockTokens(address(token), AMOUNT, recipient);

        assertEq(vault.depositNonce(), nonceBefore + 1);
        assertEq(token.balanceOf(address(vault)), vaultBalBefore + AMOUNT);
        assertEq(token.balanceOf(user), userBalBefore - AMOUNT);

        (
            address sender,
            address depositToken,
            address depositRecipient,
            uint256 amount,
            bool exists
        ) = vault.deposits(expectedId);

        assertEq(sender, user);
        assertEq(depositToken, address(token));
        assertEq(depositRecipient, recipient);
        assertEq(amount, AMOUNT);
        assertTrue(exists);
    }

    function test_LockTokensFuzz(uint96 amount) public {
        vm.assume(amount > 0);
        token.mint(user, amount);

        uint256 nonceBefore = vault.depositNonce();
        bytes32 expectedId = _computeDepositId(
            nonceBefore,
            user,
            address(token),
            amount
        );

        vm.prank(user);
        vault.lockTokens(address(token), amount, recipient);

        (, , , uint256 storedAmount, bool exists) = vault.deposits(expectedId);
        assertEq(storedAmount, amount);
        assertTrue(exists);
    }

    function test_TwoDepositsProduceDifferentDepositIds() public {
        bytes32 firstId = _lockAsUser();
        bytes32 secondId = _lockAsUser();
        assertTrue(firstId != secondId);
    }

    // ---------------------------------------------------------------
    // release
    // ---------------------------------------------------------------

    function test_RevertWhen_NonBridgeReleases() public {
        bytes32 depositId = _lockAsUser();
        bytes32 messageId = keccak256("msg-1");

        vm.prank(stranger);
        vm.expectRevert();
        vault.release(depositId, messageId);
    }

    function test_RevertWhen_DepositIdDoesNotExist() public {
        bytes32 fakeDepositId = keccak256("does-not-exist");
        bytes32 messageId = keccak256("msg-2");

        vm.prank(bridge);
        vm.expectRevert(BridgeVault.InvalidDepositId.selector);
        vault.release(fakeDepositId, messageId);
    }

    function test_RevertWhen_ReleaseTokenDesupported() public {
        bytes32 depositId = _lockAsUser();

        vm.prank(admin);
        vault.setSupportedToken(address(token), DECIMALS, false);

        bytes32 messageId = keccak256("msg-3");
        vm.prank(bridge);
        vm.expectRevert(BridgeVault.TokenNotSupported.selector);
        vault.release(depositId, messageId);
    }

    function test_RevertWhen_ReleaseWhilePaused() public {
        bytes32 depositId = _lockAsUser();

        vm.prank(admin);
        vault.pause();

        bytes32 messageId = keccak256("msg-4");
        vm.prank(bridge);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.release(depositId, messageId);
    }

    function test_ReleaseSuccess() public {
        bytes32 depositId = _lockAsUser();
        bytes32 messageId = keccak256("msg-5");

        uint256 recipientBalBefore = token.balanceOf(recipient);
        uint256 vaultBalBefore = token.balanceOf(address(vault));

        vm.expectEmit(true, true, true, true, address(vault));
        emit TokensReleased(messageId, recipient, address(token), AMOUNT);

        vm.prank(bridge);
        vault.release(depositId, messageId);

        assertEq(token.balanceOf(recipient), recipientBalBefore + AMOUNT);
        assertEq(token.balanceOf(address(vault)), vaultBalBefore - AMOUNT);
        assertTrue(vault.processedMessages(messageId));
        assertTrue(vault.releasedDeposits(depositId));
    }

    function test_RevertWhen_MessageAlreadyProcessed() public {
        bytes32 depositId1 = _lockAsUser();
        bytes32 messageId = keccak256("msg-6");

        vm.prank(bridge);
        vault.release(depositId1, messageId);

        bytes32 depositId2 = _lockAsUser();

        vm.prank(bridge);
        vm.expectRevert(BridgeVault.MessageAlreadyProcessed.selector);
        vault.release(depositId2, messageId);
    }

    function test_RevertWhen_DepositAlreadyReleased() public {
        bytes32 depositId = _lockAsUser();

        vm.prank(bridge);
        vault.release(depositId, keccak256("msg-7a"));

        // Different messageId so we pass the MessageAlreadyProcessed check
        // and reach DepositAlreadyReleased.
        vm.prank(bridge);
        vm.expectRevert(BridgeVault.DepositAlreadyReleased.selector);
        vault.release(depositId, keccak256("msg-7b"));
    }

    // ---------------------------------------------------------------
    // reentrancy
    // ---------------------------------------------------------------

    /// @dev A malicious token tries to call back into `lockTokens` from
    /// inside `transferFrom` (i.e. while the outer `lockTokens` call is
    /// still on the stack, mid-`safeTransferFrom`). `nonReentrant` must
    /// block the nested call, and — because SafeERC20 bubbles up the
    /// revert reason from the token call — the whole outer transaction
    /// reverts with `ReentrancyGuardReentrantCall`, not silently succeeding
    /// with double-counted state.
    function test_RevertWhen_ReentrantLockTokensCall() public {
        MaliciousReentrantERC20 evilToken = new MaliciousReentrantERC20(
            "Evil Token",
            "EVIL"
        );
        evilToken.setVault(vault);

        vm.prank(admin);
        vault.setSupportedToken(address(evilToken), 18, true);

        evilToken.mint(user, 1_000 ether);
        vm.prank(user);
        evilToken.approve(address(vault), type(uint256).max);

        evilToken.armLockReentry(recipient);

        uint256 nonceBefore = vault.depositNonce();

        vm.prank(user);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        vault.lockTokens(address(evilToken), AMOUNT, recipient);

        // The entire transaction reverted, so no deposit was recorded and
        // the nonce did not advance — the reentrant call did not sneak
        // through as a "successful" second deposit.
        assertEq(vault.depositNonce(), nonceBefore);
    }

    /// @dev A malicious token tries to call back into `release` from inside
    /// `transfer` (i.e. while the outer `release` call is still on the
    /// stack, mid-`safeTransfer`). The reentrant call targets a SECOND,
    /// still-unreleased deposit with a fresh messageId — arguments that
    /// would otherwise pass every check (`release` already follows
    /// checks-effects-interactions, so a same-deposit / same-message replay
    /// would be caught by state written before the external call even
    /// without a reentrancy guard). Using a distinct, valid deposit isolates
    /// what `nonReentrant` specifically contributes: it must still block
    /// the nested call purely because a `nonReentrant` function is already
    /// on the call stack.
    function test_RevertWhen_ReentrantReleaseCall() public {
        MaliciousReentrantERC20 evilToken = new MaliciousReentrantERC20(
            "Evil Token",
            "EVIL"
        );
        evilToken.setVault(vault);

        vm.prank(admin);
        vault.setSupportedToken(address(evilToken), 18, true);

        // The nested call to `release` is made by the token contract
        // itself (msg.sender = address(evilToken)), so it needs
        // BRIDGE_ROLE too — otherwise `onlyRole` (checked before
        // `nonReentrant` in the modifier order) would reject it first,
        // which would demonstrate access control working rather than
        // isolate what the reentrancy guard specifically contributes.
        // A malicious/compromised bridge relayer contract holding its own
        // BRIDGE_ROLE is the realistic scenario this simulates.
        vm.prank(admin);
        vault.grantRole(BRIDGE_ROLE, address(evilToken));

        evilToken.mint(user, 1_000 ether);
        vm.prank(user);
        evilToken.approve(address(vault), type(uint256).max);

        // First deposit: the one the outer `release` call will pay out,
        // triggering the malicious `transfer` callback.
        uint256 nonce1 = vault.depositNonce();
        bytes32 depositId1 = _computeDepositId(
            nonce1,
            user,
            address(evilToken),
            AMOUNT
        );
        vm.prank(user);
        vault.lockTokens(address(evilToken), AMOUNT, recipient);

        // Second deposit: still unreleased, valid target for the nested
        // reentrant call — if the guard were absent, this call would
        // otherwise succeed on its own merits.
        uint256 nonce2 = vault.depositNonce();
        bytes32 depositId2 = _computeDepositId(
            nonce2,
            user,
            address(evilToken),
            AMOUNT
        );
        vm.prank(user);
        vault.lockTokens(address(evilToken), AMOUNT, recipient);

        bytes32 outerMessageId = keccak256("reentrancy-outer");
        bytes32 innerMessageId = keccak256("reentrancy-inner");

        evilToken.armReleaseReentry(depositId2, innerMessageId);

        vm.prank(bridge);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        vault.release(depositId1, outerMessageId);

        // The entire transaction reverted, so nothing was released and no
        // message was marked processed — including the second, otherwise
        // perfectly valid deposit the reentrant call targeted.
        assertFalse(vault.processedMessages(outerMessageId));
        assertFalse(vault.processedMessages(innerMessageId));
        assertFalse(vault.releasedDeposits(depositId1));
        assertFalse(vault.releasedDeposits(depositId2));
    }
}
