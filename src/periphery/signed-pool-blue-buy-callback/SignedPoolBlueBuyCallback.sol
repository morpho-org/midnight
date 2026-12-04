// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {MarketParams} from "../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {ORACLE_PRICE_SCALE} from "../../../lib/morpho-blue/src/libraries/ConstantsLib.sol";
import {Market} from "../../interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {BlueBuyCallbackBase} from "../blue-buy-callback/BlueBuyCallbackBase.sol";
import {IERC20Extended} from "../blue-buy-callback/interfaces/IERC20Extended.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {ISignedPoolSwapper} from "./interfaces/ISignedPoolSwapper.sol";

/// @dev Offer data is abi.encode(MarketParams, limitPrice, swapper). The ratifier must bind all three fields.
/// @dev limitPrice is raw Midnight loan token units per raw Blue loan token unit, scaled by ORACLE_PRICE_SCALE.
/// @dev For direct same-token funding, use a zero swapper and limitPrice = ORACLE_PRICE_SCALE.
contract SignedPoolBlueBuyCallback is BlueBuyCallbackBase {
    using UtilsLib for uint256;

    error InvalidSwap();
    error ZeroInputBudget();
    error InsufficientOutput();
    error ReentrantBuy();

    event Swap(address indexed swapper, bytes32 indexed marketId, uint256 sourceAssets, uint256 buyerAssets);

    bool private transient swapping;

    // forge-lint: disable-next-item(modifier-used-only-once) Keep the lock around the entire callback.
    modifier nonReentrant() {
        require(!swapping, ReentrantBuy());
        swapping = true;
        _;
        swapping = false;
    }

    constructor(address _owner, address _midnight, address _blue) BlueBuyCallbackBase(_owner, _midnight, _blue) {}

    function onBuy(
        bytes32 id,
        Market memory market,
        uint256 buyerAssets,
        uint256,
        uint256,
        address buyer,
        bytes memory data
    ) external nonReentrant returns (bytes32) {
        _checkBuyer(buyer);
        (MarketParams memory blueMarket, uint256 limitPrice, ISignedPoolSwapper swapper) =
            abi.decode(data, (MarketParams, uint256, ISignedPoolSwapper));
        _validateSwap(blueMarket.loanToken, market.loanToken, limitPrice, swapper);

        if (address(swapper) == address(0)) {
            _withdrawFromBlue(blueMarket, buyerAssets);
        } else if (buyerAssets > 0) {
            uint256 maxSourceAssets = buyerAssets.mulDivDown(ORACLE_PRICE_SCALE, limitPrice);
            require(maxSourceAssets > 0, ZeroInputBudget());
            uint256 sourceAssets = _swapFromBlue(blueMarket, market.loanToken, swapper, maxSourceAssets, buyerAssets);
            emit Swap(address(swapper), id, sourceAssets, buyerAssets);
        }
        ERC20Lib.safeApprove(market.loanToken, MIDNIGHT, buyerAssets);
        return CALLBACK_SUCCESS;
    }

    /// @dev Blue funding bound in Midnight loan-token units. Pool liquidity and current prices require simulation.
    function buyerAssetsBound(bytes32, Market memory market, address, bytes memory data)
        external
        view
        returns (uint256)
    {
        (MarketParams memory blueMarket, uint256 limitPrice, ISignedPoolSwapper swapper) =
            abi.decode(data, (MarketParams, uint256, ISignedPoolSwapper));
        _validateSwap(blueMarket.loanToken, market.loanToken, limitPrice, swapper);
        uint256 sourceAssets = _blueAssetsBound(blueMarket);
        return address(swapper) == address(0) ? sourceAssets : sourceAssets.mulDivDown(limitPrice, ORACLE_PRICE_SCALE);
    }

    function _swapFromBlue(
        MarketParams memory blueMarket,
        address loanToken,
        ISignedPoolSwapper swapper,
        uint256 maxSourceAssets,
        uint256 buyerAssets
    ) internal returns (uint256) {
        address sourceToken = blueMarket.loanToken;
        uint256 sourceBalanceBefore = IERC20Extended(sourceToken).balanceOf(address(this));
        uint256 loanBalanceBefore = IERC20Extended(loanToken).balanceOf(address(this));
        _withdrawFromBlue(blueMarket, maxSourceAssets);

        ERC20Lib.safeApprove(sourceToken, address(swapper), maxSourceAssets);
        swapper.swapExactOutput(sourceToken, loanToken, buyerAssets, maxSourceAssets);
        ERC20Lib.safeApprove(sourceToken, address(swapper), 0);

        uint256 unusedSourceAssets =
            UtilsLib.min(IERC20Extended(sourceToken).balanceOf(address(this)) - sourceBalanceBefore, maxSourceAssets);
        if (unusedSourceAssets > 0) SafeTransferLib.safeTransfer(sourceToken, OWNER, unusedSourceAssets);
        uint256 loanBalanceAfter = IERC20Extended(loanToken).balanceOf(address(this));
        require(loanBalanceAfter.zeroFloorSub(loanBalanceBefore) >= buyerAssets, InsufficientOutput());

        return maxSourceAssets - unusedSourceAssets;
    }

    function _validateSwap(address sourceToken, address loanToken, uint256 limitPrice, ISignedPoolSwapper swapper)
        internal
        pure
    {
        if (address(swapper) == address(0)) {
            require(sourceToken == loanToken && limitPrice == ORACLE_PRICE_SCALE, InvalidSwap());
        } else {
            require(sourceToken != loanToken && limitPrice != 0, InvalidSwap());
        }
    }
}
