// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {CALLBACK_SUCCESS} from "../../../libraries/ConstantsLib.sol";
import {SafeTransferLib} from "../../../libraries/SafeTransferLib.sol";
import {IERC20Extended} from "../../blue-buy-callback/interfaces/IERC20Extended.sol";
import {ERC20Lib} from "../../libraries/ERC20Lib.sol";
import {ISwapper} from "../interfaces/ISwapper.sol";

/// @dev Permissionless. Fund only in the transaction calling onSwap. Anyone can spend balances left here.
abstract contract BaseSwapper is ISwapper {
    error SameToken();
    error InsufficientOutput();

    /// @dev Pays the caller exactly minAmountOut and sends this fill's surplus and unspent input to the recipient.
    function onSwap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes memory data)
        external
        returns (bytes32)
    {
        require(tokenIn != tokenOut, SameToken());
        uint256 inputBefore = IERC20Extended(tokenIn).balanceOf(address(this)) - amountIn;
        uint256 outputBefore = IERC20Extended(tokenOut).balanceOf(address(this));

        (address spender, address recipient, bytes memory callData) =
            buildSwap(tokenIn, tokenOut, amountIn, minAmountOut, data);
        ERC20Lib.safeApprove(tokenIn, spender, amountIn);
        (bool success, bytes memory result) = spender.call(callData);
        if (!success) {
            assembly ("memory-safe") {
                revert(add(result, 0x20), mload(result))
            }
        }
        ERC20Lib.safeApprove(tokenIn, spender, 0);

        uint256 output = IERC20Extended(tokenOut).balanceOf(address(this)) - outputBefore;
        require(output >= minAmountOut, InsufficientOutput());
        uint256 unused = IERC20Extended(tokenIn).balanceOf(address(this)) - inputBefore;
        SafeTransferLib.safeTransfer(tokenOut, msg.sender, minAmountOut);
        if (output > minAmountOut) SafeTransferLib.safeTransfer(tokenOut, recipient, output - minAmountOut);
        if (unused > 0) SafeTransferLib.safeTransfer(tokenIn, recipient, unused);
        return CALLBACK_SUCCESS;
    }

    function buildSwap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes memory data)
        internal
        view
        virtual
        returns (address spender, address recipient, bytes memory callData);
}
