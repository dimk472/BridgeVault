// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/AccessControl.sol";
import "@openzeppelin/contracts/utils/Pausable.sol";

contract BridgeVault is ReentrancyGuard, AccessControl, Pausable {
    using SafeERC20 for IERC20;
    bytes32 public constant BRIDGE_ROLE = keccak256("BRIDGE_ROLE");
    uint256 public depositNonce;

    mapping(address => SupportedToken) public SupportedTokens;
    mapping(bytes32 => bool) public processedMessages;
    mapping(bytes32 => Deposit) public deposits;
    mapping(bytes32 => bool) public releasedDeposits;

    error AmountisZero();
    error InvalidTokenAddress();
    error InvalidSenderAddress();
    error MessageAlreadyProcessed();
    error InvalidDecimals();
    error InvalidRecipient();
    error InvalidDepositId();
    error DepositAlreadyReleased();
    error TokenNotSupported();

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

    struct Deposit {
        address sender;
        address token;
        address recipient;
        uint256 amount;
        bool exists;
    }

    struct SupportedToken {
        address tokenAddress;
        uint8 decimals;
        bool isSupported;
    }

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
    }

    function pause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    function lockTokens(
        address token,
        uint256 amount,
        address recipient
    ) external nonReentrant whenNotPaused {
        if (amount == 0) {
            revert AmountisZero();
        }
        if (token == address(0)) {
            revert InvalidTokenAddress();
        }
        if (recipient == address(0)) {
            revert InvalidRecipient();
        }
        if (msg.sender == address(0)) {
            revert InvalidSenderAddress();
        }

        if (!SupportedTokens[token].isSupported) {
            revert TokenNotSupported();
        }

        uint256 nonce = depositNonce++;

        bytes32 depositId = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                nonce,
                msg.sender,
                token,
                amount
            )
        );

        deposits[depositId] = Deposit({
            sender: msg.sender,
            token: token,
            recipient: recipient,
            amount: amount,
            exists: true
        });

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        emit TokensLocked(depositId, msg.sender, token, amount);
    }

    function release(
        bytes32 depositId,
        bytes32 messageId
    ) external onlyRole(BRIDGE_ROLE) nonReentrant whenNotPaused {
        Deposit memory deposit = deposits[depositId];

        if (!deposit.exists) {
            revert InvalidDepositId();
        }

        if (!SupportedTokens[deposit.token].isSupported) {
            revert TokenNotSupported();
        }
        if (deposit.amount == 0) {
            revert AmountisZero();
        }

        if (deposit.recipient == address(0)) {
            revert InvalidRecipient();
        }

        if (processedMessages[messageId]) {
            revert MessageAlreadyProcessed();
        }
        processedMessages[messageId] = true;

        if (releasedDeposits[depositId]) {
            revert DepositAlreadyReleased();
        }

        releasedDeposits[depositId] = true;

        IERC20(deposit.token).safeTransfer(deposit.recipient, deposit.amount);

        emit TokensReleased(
            messageId,
            deposit.recipient,
            deposit.token,
            deposit.amount
        );
    }

    function setSupportedToken(
        address _tokenAddress,
        uint8 _decimals,
        bool _supported
    ) public onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_tokenAddress == address(0)) {
            revert InvalidTokenAddress();
        }
        if (_decimals == 0) {
            revert InvalidDecimals();
        }
        if (SupportedTokens[_tokenAddress].isSupported == _supported) {
            revert InvalidTokenAddress();
        }
        SupportedTokens[_tokenAddress] = SupportedToken({
            tokenAddress: _tokenAddress,
            decimals: _decimals,
            isSupported: _supported
        });
        emit SupportedTokenUpdated(_tokenAddress, _decimals, _supported);
    }
}
