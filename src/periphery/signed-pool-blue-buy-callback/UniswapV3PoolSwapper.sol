// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {ISignedPoolSwapper} from "./interfaces/ISignedPoolSwapper.sol";

interface ISwapRouter02 {
    struct ExactOutputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountOut;
        uint256 amountInMaximum;
        uint160 sqrtPriceLimitX96;
    }

    function exactOutputSingle(ExactOutputSingleParams calldata params) external payable returns (uint256 amountIn);
}

/// @dev With the canonical SwapRouter02, the offer's token pair and this adapter's fee identify a single Uniswap V3 pool.
contract UniswapV3PoolSwapper is ISignedPoolSwapper {
    ISwapRouter02 public immutable SWAP_ROUTER;
    uint24 public immutable POOL_FEE;

    constructor(ISwapRouter02 _swapRouter, uint24 _poolFee) {
        SWAP_ROUTER = _swapRouter;
        POOL_FEE = _poolFee;
    }

    function swapExactOutput(address tokenIn, address tokenOut, uint256 amountOut, uint256 maxAmountIn) external {
        SafeTransferLib.safeTransferFrom(tokenIn, msg.sender, address(this), maxAmountIn);
        ERC20Lib.safeApprove(tokenIn, address(SWAP_ROUTER), maxAmountIn);
        uint256 amountIn = SWAP_ROUTER.exactOutputSingle(
            ISwapRouter02.ExactOutputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: POOL_FEE,
                recipient: msg.sender,
                amountOut: amountOut,
                amountInMaximum: maxAmountIn,
                sqrtPriceLimitX96: 0
            })
        );
        ERC20Lib.safeApprove(tokenIn, address(SWAP_ROUTER), 0);

        uint256 unusedInput = maxAmountIn - amountIn;
        if (unusedInput > 0) SafeTransferLib.safeTransfer(tokenIn, msg.sender, unusedInput);
    }
}
