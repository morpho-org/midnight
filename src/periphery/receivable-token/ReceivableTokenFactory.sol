// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ReceivableToken} from "./ReceivableToken.sol";
import {IReceivableTokenFactory} from "./interfaces/IReceivableTokenFactory.sol";

/// @dev Deploys `ReceivableToken`s with caller-scoped CREATE2 salts.
contract ReceivableTokenFactory is IReceivableTokenFactory {
    address public immutable midnight;

    mapping(address account => bool) public isReceivableToken;

    constructor(address _midnight) {
        midnight = _midnight;
        emit Constructor(_midnight);
    }

    /// @dev Namespaces `salt` by caller so another account cannot reserve the same address.
    /// @dev Returns the address of the deployed ReceivableToken.
    function createReceivableToken(
        address signer,
        address whitelister,
        address asset,
        string memory name,
        string memory symbol,
        bytes32 salt
    ) external returns (address) {
        require(signer != address(0), InvalidSigner());
        bytes32 callerSalt = keccak256(abi.encode(msg.sender, salt));
        address newReceivableToken =
            address(new ReceivableToken{salt: callerSalt}(midnight, asset, whitelister, signer, name, symbol));

        isReceivableToken[newReceivableToken] = true;
        emit CreateReceivableToken(signer, asset, newReceivableToken, whitelister, name, symbol, salt, msg.sender);

        return newReceivableToken;
    }
}
