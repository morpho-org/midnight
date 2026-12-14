// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

struct Signature {
    uint8 v;
    bytes32 r;
    bytes32 s;
}

bytes32 constant REPORT_TYPEHASH = keccak256("Report(uint256 nonce,int256 amount)");
bytes32 constant EIP712_DOMAIN_TYPEHASH = keccak256("EIP712Domain(uint256 chainId,address verifyingContract)");

interface IReceivableQueue {
    error InvalidNonce();
    error InvalidSignature();
    error InvalidAmount();
    error NotOwner();

    // forgefmt: disable-start
    event SetOwner(address indexed newOwner, address indexed caller);
    event SetBeneficiary(address indexed newBeneficiary, address indexed caller);
    event Whitelist(address indexed account, address indexed caller);
    event SetIsAuthorized(address indexed caller, address indexed operator, bool newIsAuthorized);
    event SubmitReport(uint256 indexed nonce, int256 amount, address indexed token, uint256 borrowPower, uint256 deficit, address caller);
    event Distribute(address indexed token, uint256 amount, address indexed caller);
    event Pop(address indexed token, address indexed caller);
    // forgefmt: disable-end

    function factory() external view returns (address);
    function midnight() external view returns (address);
    function asset() external view returns (address);
    function owner() external view returns (address);
    function beneficiary() external view returns (address);
    function signer() external view returns (address);
    function isWhitelisted(address account) external view returns (bool);
    function isAuthorized(address account, address operator) external view returns (bool);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);

    function length() external view returns (uint256);
    function tokenAt(uint256 index) external view returns (address);
    function head() external view returns (uint256);
    function borrowPower(address token) external view returns (uint256);
    function paid(address token) external view returns (uint256);
    function deficit() external view returns (uint256);
    function nextNonce() external view returns (uint256);
    function setOwner(address newOwner) external;
    function setBeneficiary(address newBeneficiary) external;
    function whitelist(address account) external;
    function setIsAuthorized(address operator, bool newIsAuthorized) external;
    function submitReport(uint256 nonce, int256 amount, Signature calldata signature) external returns (address token);
    function distribute(uint256 maxTokens) external returns (uint256 distributed);
}
