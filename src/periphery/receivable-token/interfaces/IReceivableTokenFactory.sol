// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

struct Signature {
    uint8 v;
    bytes32 r;
    bytes32 s;
}

/// @dev keccak256("CreateReceivableToken(address whitelister,address settler,address asset,string name,string symbol,bytes32 root,uint256 totalReported,uint256 nonce)").
bytes32 constant CREATE_RECEIVABLE_TOKEN_TYPEHASH = 0x1cd60af1647b8e2c62f81d9c0cdc0a7333c6fc50a49007a052e29856b5897528;

/// @dev keccak256("EIP712Domain(uint256 chainId,address verifyingContract)").
bytes32 constant EIP712_DOMAIN_TYPEHASH = 0x47e79534a245952e8b16893a336b85a3d9ea9fa8c573f3d803afb92a79469218;

interface IReceivableTokenFactory {
    /// ERRORS ///
    error InvalidNonce();
    error InvalidSignature();

    // forgefmt: disable-start
    /// EVENTS ///
    event Constructor(address indexed midnight);
    event CreateReceivableToken(address indexed signer, address indexed asset, address indexed newReceivableToken, address whitelister, address settler, string name, string symbol, bytes32 root, uint256 totalReported, uint256 nonce, address caller);

    /// FUNCTIONS ///
    function midnight() external view returns (address);
    function isReceivableToken(address account) external view returns (bool);
    function nonces(address signer) external view returns (uint256);
    function createReceivableToken(address signer, address whitelister, address settler, address asset, string memory name, string memory symbol, bytes32 root, uint256 totalReported, uint256 nonce, Signature memory signature) external returns (address newReceivableToken);
    // forgefmt: disable-end
}
