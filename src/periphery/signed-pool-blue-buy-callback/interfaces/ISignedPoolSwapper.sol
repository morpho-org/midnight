// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

interface ISignedPoolSwapper {
    /// @dev Use at most maxAmountIn of tokenIn from the caller's allowance. Send amountOut of tokenOut and any unused input to the caller.
    function swapExactOutput(address tokenIn, address tokenOut, uint256 amountOut, uint256 maxAmountIn) external;
}
