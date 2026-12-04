// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {IMorpho, MarketParams} from "../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "../../../lib/morpho-blue/src/libraries/MarketParamsLib.sol";
import {MorphoBalancesLib} from "../../../lib/morpho-blue/src/libraries/periphery/MorphoBalancesLib.sol";
import {SharesMathLib} from "../../../lib/morpho-blue/src/libraries/SharesMathLib.sol";
import {IBuyerAssetsBound} from "../../interfaces/ICallbacks.sol";
import {IMidnight, Market, Offer} from "../../interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS, ORACLE_PRICE_SCALE, WAD} from "../../libraries/ConstantsLib.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {TickLib} from "../../libraries/TickLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {IERC20Extended} from "../blue-buy-callback/interfaces/IERC20Extended.sol";
import {ISwapper} from "./interfaces/ISwapper.sol";

/// @dev Fills a lender's signed buy offer with the lender's Blue supply. The lender does not use a Midnight callback.
contract BlueSwapAndTake is IBuyerAssetsBound {
    using MarketParamsLib for MarketParams;
    using MorphoBalancesLib for IMorpho;
    using SharesMathLib for uint256;
    using UtilsLib for uint256;

    error InvalidOffer();
    error InvalidSwap();
    error InsufficientOutput();
    error BuyerAssetsMismatch(uint256 expected, uint256 actual);

    IMidnight public immutable MIDNIGHT;
    IMorpho public immutable BLUE;
    address public immutable ECRECOVER_RATIFIER;

    constructor(IMidnight midnight, IMorpho blue, address ecrecoverRatifier) {
        MIDNIGHT = midnight;
        BLUE = blue;
        ECRECOVER_RATIFIER = ecrecoverRatifier;
    }

    /// @dev The signed offer includes callbackData = abi.encode(swapAndTake, blueMarket, limitPrice). A direct Midnight take ignores these data.
    /// @dev limitPrice is the minimum raw Midnight loan token units per raw Blue loan token unit, scaled by 1e36.
    /// @dev The maker authorizes this contract on Blue, authorizes ECRECOVER_RATIFIER on Midnight, and approves Midnight for the loan token.
    /// @dev The caller authorizes this contract on Midnight and chooses the receiver and optional seller callback.
    /// @dev A zero swapper withdraws directly to the maker when the loan tokens match and limitPrice is 1e36.
    function fill(
        Offer calldata offer,
        bytes calldata ratifierData,
        uint256 units,
        ISwapper swapper,
        bytes calldata swapData,
        address receiver,
        address sellerCallback,
        bytes calldata sellerCallbackData
    ) external returns (uint256, uint256) {
        (address swapAndTake, MarketParams memory blueMarket, uint256 limitPrice) =
            abi.decode(offer.callbackData, (address, MarketParams, uint256));
        require(
            offer.buy && offer.callback == address(0) && offer.ratifier == ECRECOVER_RATIFIER
                && swapAndTake == address(this),
            InvalidOffer()
        );

        uint256 buyerAssets = units.mulDivDown(TickLib.tickToPrice(offer.tick), WAD);
        if (buyerAssets != 0) {
            address loanToken = offer.market.loanToken;
            if (address(swapper) == address(0)) {
                require(blueMarket.loanToken == loanToken && limitPrice == ORACLE_PRICE_SCALE, InvalidSwap());
                BLUE.withdraw(blueMarket, buyerAssets, 0, offer.maker, offer.maker);
            } else {
                uint256 sourceAssets = buyerAssets.mulDivDown(ORACLE_PRICE_SCALE, limitPrice);
                uint256 beforeBalance = IERC20Extended(loanToken).balanceOf(address(this));
                if (sourceAssets != 0) BLUE.withdraw(blueMarket, sourceAssets, 0, offer.maker, address(swapper));
                require(
                    swapper.onSwap(blueMarket.loanToken, loanToken, sourceAssets, buyerAssets, swapData)
                        == CALLBACK_SUCCESS,
                    InvalidSwap()
                );
                uint256 received = IERC20Extended(loanToken).balanceOf(address(this)) - beforeBalance;
                require(received >= buyerAssets, InsufficientOutput());
                SafeTransferLib.safeTransfer(loanToken, offer.maker, received);
            }
        }

        (uint256 actualBuyerAssets, uint256 sellerAssets) =
            MIDNIGHT.take(offer, ratifierData, units, msg.sender, receiver, sellerCallback, sellerCallbackData);
        require(actualBuyerAssets == buyerAssets, BuyerAssetsMismatch(buyerAssets, actualBuyerAssets));
        return (actualBuyerAssets, sellerAssets);
    }

    /// @dev Returns a conservative Blue funding bound in Midnight loan-token units. Pass the offer maker and its signed callbackData.
    /// @dev Does not check the offer or swap route. May underestimate the bound if the maker is Blue's fee recipient.
    function buyerAssetsBound(bytes32, Market memory, address buyer, bytes calldata data)
        external
        view
        returns (uint256)
    {
        (, MarketParams memory blueMarket, uint256 limitPrice) = abi.decode(data, (address, MarketParams, uint256));
        (uint256 totalSupplyAssets, uint256 totalSupplyShares, uint256 totalBorrowAssets,) =
            BLUE.expectedMarketBalances(blueMarket);
        uint256 supplyAssets =
            BLUE.position(blueMarket.id(), buyer).supplyShares.toAssetsDown(totalSupplyAssets, totalSupplyShares);
        uint256 liquidity = totalSupplyAssets - totalBorrowAssets;
        uint256 blueBalance = IERC20Extended(blueMarket.loanToken).balanceOf(address(BLUE));

        return
            UtilsLib.min(UtilsLib.min(supplyAssets, liquidity), blueBalance).mulDivDown(limitPrice, ORACLE_PRICE_SCALE);
    }
}
