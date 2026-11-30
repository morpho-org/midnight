// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

interface IReceivableTokenFactory {
    /// ERRORS ///
    error InvalidSigner();

    // forgefmt: disable-start
    /// EVENTS ///
    event Constructor(address indexed midnight);
    event CreateReceivableToken(address indexed signer, address indexed asset, address indexed newReceivableToken, address whitelister, string name, string symbol, bytes32 salt, address caller);

    /// FUNCTIONS ///
    function midnight() external view returns (address);
    function isReceivableToken(address account) external view returns (bool);
    function createReceivableToken(address signer, address whitelister, address asset, string memory name, string memory symbol, bytes32 salt) external returns (address newReceivableToken);
    // forgefmt: disable-end
}
