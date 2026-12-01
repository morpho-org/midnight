// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {IMorpho, MarketParams} from "../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {IMidnight, Offer} from "../../interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS, ORACLE_PRICE_SCALE, WAD} from "../../libraries/ConstantsLib.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {TickLib} from "../../libraries/TickLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {IERC20Extended} from "../blue-buy-callback/interfaces/IERC20Extended.sol";
import {ISwapper} from "./interfaces/ISwapper.sol";

/// @dev Fills a lender's signed buy offer with the lender's Blue supply. Neither side uses a Midnight callback.
contract BlueSwapAndTake {
    using UtilsLib for uint256;

    error InvalidOffer();
    error InvalidSwap();
    error InsufficientOutput();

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
    /// @dev The caller authorizes this contract on Midnight and receives the sale proceeds.
    function fill(
        Offer calldata offer,
        bytes calldata ratifierData,
        uint256 units,
        ISwapper swapper,
        bytes calldata swapData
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
            uint256 sourceAssets = buyerAssets.mulDivDown(ORACLE_PRICE_SCALE, limitPrice);
            address loanToken = offer.market.loanToken;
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

        return MIDNIGHT.take(offer, ratifierData, units, msg.sender, msg.sender, address(0), hex"");
    }
}
