// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

interface IReceivableQueueFactory {
    error NotQueue();

    // forgefmt: disable-start
    event Constructor(address indexed midnight, address indexed caller);
    event CreateQueue(address indexed queue, address indexed acquirer, address indexed asset, address signer, address whitelister, string name, string symbol, address caller);
    // forgefmt: disable-end

    function midnight() external view returns (address);
    function isQueue(address queue) external view returns (bool);
    function isReceivableToken(address token) external view returns (bool);
    function createQueue(
        address acquirer,
        address asset,
        address signer,
        address whitelister,
        string memory name,
        string memory symbol
    ) external returns (address queue);
    function computeQueueAddress(
        address acquirer,
        address asset,
        address signer,
        address whitelister,
        string memory name,
        string memory symbol
    ) external view returns (address queue);
    function registerToken(address token) external;
}
