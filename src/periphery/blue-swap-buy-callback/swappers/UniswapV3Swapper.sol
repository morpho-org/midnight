// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {BaseSwapper} from "./BaseSwapper.sol";

interface IUniswapV3SwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut);
}

/// @dev Single-hop swaps through the original Uniswap V3 SwapRouter. Data is abi.encode(uint24 fee, address recipient).
contract UniswapV3Swapper is BaseSwapper {
    address public immutable SWAP_ROUTER;

    constructor(address swapRouter) {
        SWAP_ROUTER = swapRouter;
    }

    function buildSwap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes memory data)
        internal
        view
        override
        returns (address, address, bytes memory)
    {
        (uint24 fee, address recipient) = abi.decode(data, (uint24, address));
        IUniswapV3SwapRouter.ExactInputSingleParams memory params = IUniswapV3SwapRouter.ExactInputSingleParams({
            tokenIn: tokenIn,
            tokenOut: tokenOut,
            fee: fee,
            recipient: address(this),
            deadline: block.timestamp,
            amountIn: amountIn,
            amountOutMinimum: minAmountOut,
            sqrtPriceLimitX96: 0
        });
        return (SWAP_ROUTER, recipient, abi.encodeCall(IUniswapV3SwapRouter.exactInputSingle, (params)));
    }
}
