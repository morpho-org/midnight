// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ReceivableQueue} from "./ReceivableQueue.sol";
import {IReceivableQueueFactory} from "./interfaces/IReceivableQueueFactory.sol";

/// @dev Deploys and registers deterministic queues, which create their tokens through the token factory.
contract ReceivableQueueFactory is IReceivableQueueFactory {
    address public immutable tokenFactory;

    mapping(address queue => bool) public isQueue;

    constructor(address _tokenFactory) {
        tokenFactory = _tokenFactory;
        emit Constructor(_tokenFactory, msg.sender);
    }

    function createQueue(
        address owner,
        address beneficiary,
        address asset,
        address signer,
        string memory name,
        string memory symbol
    ) external returns (address queue) {
        bytes32 salt = keccak256(abi.encode(owner, beneficiary, asset, signer, name, symbol));
        queue = address(new ReceivableQueue{salt: salt}(tokenFactory, owner, beneficiary, asset, signer, name, symbol));
        isQueue[queue] = true;
        emit CreateQueue(queue, owner, beneficiary, asset, signer, name, symbol, msg.sender);
    }
}
