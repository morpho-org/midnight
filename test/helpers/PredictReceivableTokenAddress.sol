// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {StdConstants} from "../../lib/forge-std/src/StdConstants.sol";
import {ReceivableToken} from "../../src/periphery/receivable-token/ReceivableToken.sol";

function predictReceivableTokenAddress(
    address factory,
    address midnight,
    address issuer,
    address settler,
    address asset,
    string memory name,
    string memory symbol,
    bytes32 salt
) pure returns (address) {
    bytes memory initCode = bytes.concat(
        type(ReceivableToken).creationCode, abi.encode(midnight, issuer, settler, asset, name, symbol)
    );
    return StdConstants.VM.computeCreate2Address(salt, keccak256(initCode), factory);
}
