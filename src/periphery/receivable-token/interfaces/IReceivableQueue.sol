// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

struct Signature {
    uint8 v;
    bytes32 r;
    bytes32 s;
}

bytes32 constant SETTLEMENT_TYPEHASH = keccak256("Settlement(uint256 nonce,int256 amount,uint64 settlementDate)");
bytes32 constant EIP712_DOMAIN_TYPEHASH = keccak256("EIP712Domain(uint256 chainId,address verifyingContract)");

interface IReceivableQueue {
    error InvalidNonce();
    error InvalidSignature();
    error InvalidAmount();

    // forgefmt: disable-start
    event PushSettlement(uint256 indexed nonce, int256 amount, uint64 settlementDate, address indexed token, uint256 borrowPower, uint256 deficit, address caller);
    event Distribute(address indexed token, uint256 amount, address indexed caller);
    event Pop(address indexed token, address indexed caller);
    // forgefmt: disable-end

    function factory() external view returns (address);
    function midnight() external view returns (address);
    function asset() external view returns (address);
    function acquirer() external view returns (address);
    function signer() external view returns (address);
    function whitelister() external view returns (address);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);

    function length() external view returns (uint256);
    function tokenAt(uint256 index) external view returns (address);
    function head() external view returns (uint256);
    function borrowPower(address token) external view returns (uint256);
    function paid(address token) external view returns (uint256);
    function outstanding() external view returns (uint256);
    function deficit() external view returns (uint256);
    function nextNonce() external view returns (uint256);
    function computeTokenAddress(uint256 nonce) external view returns (address);

    function pendingToken() external view returns (uint256 borrowPower_, uint64 settlementDate, uint256 nonce);
    function pushSettlement(uint256 nonce, int256 amount, uint64 settlementDate, Signature calldata signature)
        external
        returns (address token);
    function distribute(uint256 maxTokens) external returns (uint256 distributed);
}
