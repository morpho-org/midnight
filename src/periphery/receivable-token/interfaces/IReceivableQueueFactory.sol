// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

interface IReceivableQueueFactory {
    error NotQueue();

    // forgefmt: disable-start
    event Constructor(address indexed midnight, address indexed caller);
    event CreateQueue(address indexed queue, address owner, address indexed beneficiary, address indexed asset, address signer, string name, string symbol, address caller);
    // forgefmt: disable-end

    function midnight() external view returns (address);
    function isQueue(address queue) external view returns (bool);
    function isReceivableToken(address token) external view returns (bool);
    function createQueue(
        address owner,
        address beneficiary,
        address asset,
        address signer,
        string memory name,
        string memory symbol
    ) external returns (address queue);
    function registerToken(address token) external;
}
