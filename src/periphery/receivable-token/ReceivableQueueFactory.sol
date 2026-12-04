// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ReceivableQueue} from "./ReceivableQueue.sol";
import {IReceivableQueueFactory} from "./interfaces/IReceivableQueueFactory.sol";

/// @dev Deploys and registers deterministic queues and records the receivable tokens they create.
contract ReceivableQueueFactory is IReceivableQueueFactory {
    address public immutable midnight;

    mapping(address queue => bool) public isQueue;
    mapping(address token => bool) public isReceivableToken;

    constructor(address _midnight) {
        midnight = _midnight;
        emit Constructor(_midnight, msg.sender);
    }

    function createQueue(
        address acquirer,
        address asset,
        address signer,
        address whitelister,
        string memory name,
        string memory symbol
    ) external returns (address queue) {
        bytes32 salt = keccak256(abi.encode(acquirer, asset, signer, whitelister, name, symbol));
        queue = address(new ReceivableQueue{salt: salt}(midnight, acquirer, asset, signer, whitelister, name, symbol));
        isQueue[queue] = true;
        emit CreateQueue(queue, acquirer, asset, signer, whitelister, name, symbol, msg.sender);
    }

    function computeQueueAddress(
        address acquirer,
        address asset,
        address signer,
        address whitelister,
        string memory name,
        string memory symbol
    ) external view returns (address queue) {
        bytes32 salt = keccak256(abi.encode(acquirer, asset, signer, whitelister, name, symbol));
        bytes32 initCodeHash = keccak256(
            bytes.concat(
                type(ReceivableQueue).creationCode,
                abi.encode(midnight, acquirer, asset, signer, whitelister, name, symbol)
            )
        );
        return address(uint160(uint256(keccak256(abi.encodePacked(hex"ff", address(this), salt, initCodeHash)))));
    }

    function registerToken(address token) external {
        require(isQueue[msg.sender], NotQueue());
        isReceivableToken[token] = true;
    }
}
