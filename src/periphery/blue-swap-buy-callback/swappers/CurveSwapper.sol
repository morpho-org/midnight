// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {BaseSwapper} from "./BaseSwapper.sol";

interface IStableSwap {
    function coins(uint256 index) external view returns (address);
    function exchange(int128 i, int128 j, uint256 dx, uint256 minDy) external;
}

/// @dev Direct StableSwap exchanges. Data is abi.encode(address pool, uint8 i, uint8 j, address recipient).
contract CurveSwapper is BaseSwapper {
    error InvalidCoins();

    function buildSwap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes memory data)
        internal
        view
        override
        returns (address, address, bytes memory)
    {
        (IStableSwap pool, uint8 i, uint8 j, address recipient) = abi.decode(data, (IStableSwap, uint8, uint8, address));
        require(pool.coins(i) == tokenIn && pool.coins(j) == tokenOut, InvalidCoins());
        return (
            address(pool),
            recipient,
            abi.encodeCall(IStableSwap.exchange, (int128(uint128(i)), int128(uint128(j)), amountIn, minAmountOut))
        );
    }
}
