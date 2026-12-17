// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {BaseSwapper} from "./BaseSwapper.sol";

/// @dev Data is abi.encode(bytes transactionData, address recipient) for a 0x AllowanceHolder quote.
/// @dev Quote with this swapper as taker, sellEntireBalance=true and slippageBps=10000.
/// BaseSwapper enforces the actual fill's minimum against fresh output.
contract ZeroExSwapper is BaseSwapper {
    address public immutable ALLOWANCE_HOLDER;

    constructor(address allowanceHolder) {
        ALLOWANCE_HOLDER = allowanceHolder;
    }

    function buildSwap(address, address, uint256, uint256, bytes memory data)
        internal
        view
        override
        returns (address, address, bytes memory)
    {
        (bytes memory transactionData, address recipient) = abi.decode(data, (bytes, address));
        return (ALLOWANCE_HOLDER, recipient, transactionData);
    }
}
