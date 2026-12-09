// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ReceivableToken} from "./ReceivableToken.sol";
import {IReceivableTokenFactory} from "./interfaces/IReceivableTokenFactory.sol";

/// @dev Deploys and registers deterministic receivable tokens. Anyone can create a token and is its issuer.
contract ReceivableTokenFactory is IReceivableTokenFactory {
    address public immutable midnight;

    mapping(address token => bool) public isReceivableToken;

    constructor(address _midnight) {
        midnight = _midnight;
        emit Constructor(_midnight, msg.sender);
    }

    /// @dev The caller is the issuer of the token. The token logs its other parameters at construction.
    function createToken(address settler, address asset, string memory name, string memory symbol, bytes32 salt)
        external
        returns (address token)
    {
        token = address(new ReceivableToken{salt: salt}(midnight, msg.sender, settler, asset, name, symbol));
        isReceivableToken[token] = true;
        emit CreateToken(token, msg.sender, salt);
    }
}
