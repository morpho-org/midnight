// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {StdConstants} from "../../lib/forge-std/src/StdConstants.sol";
import {ReceivableToken} from "../../src/periphery/receivable-token/ReceivableToken.sol";

function predictReceivableTokenAddress(address queue, uint256 nonce) pure returns (address) {
    return StdConstants.VM.computeCreate2Address(bytes32(nonce), keccak256(type(ReceivableToken).creationCode), queue);
}
