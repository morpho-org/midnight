// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {Signature} from "./IReceivableToken.sol";

struct ReceivableTokenDeployment {
    address signer;
    address whitelister;
    address asset;
    string name;
    string symbol;
    uint256 nonce;
}

/// @dev keccak256("CreateReceivableToken(address whitelister,address asset,string name,string symbol,uint256 nonce)").
bytes32 constant CREATE_RECEIVABLE_TOKEN_TYPEHASH = 0x10793306a6212da667ba0987ad23f025cfaf58c02b54ddcee22169e31cbcbb67;

interface IReceivableTokenFactory {
    /// ERRORS ///
    error InvalidNonce();
    error InvalidSignature();
    error InvalidSigner();

    // forgefmt: disable-start
    /// EVENTS ///
    event Constructor(address indexed midnight);
    event CreateReceivableToken(address indexed signer, address indexed asset, address indexed newReceivableToken, address whitelister, string name, string symbol, uint256 nonce, address caller);

    /// FUNCTIONS ///
    function midnight() external view returns (address);
    function isReceivableToken(address account) external view returns (bool);
    function nonces(address signer) external view returns (uint256);
    function predictReceivableToken(address signer, uint256 nonce) external view returns (address);
    function deploymentParameters() external view returns (ReceivableTokenDeployment memory);
    function createReceivableToken(address signer, address whitelister, address asset, string memory name, string memory symbol, uint256 nonce, Signature memory signature) external returns (address newReceivableToken);
    // forgefmt: disable-end
}
