// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {Offer} from "../../interfaces/IMidnight.sol";
import {HashLib} from "./HashLib.sol";

/// @dev keccak256(bytes.concat(SLH_DSA_PRICE_RATIFIER_OFFER_TYPE, COLLATERAL_PARAMS_TYPE, MARKET_TYPE)).
bytes32 constant SLH_DSA_PRICE_RATIFIER_OFFER_TYPEHASH =
    0x1093acea065e0c6734611369c54d2f6ec16ed9c668e44b8557ffab4846d53cae;

/// @dev The SlhDsaPriceRatifier's own EIP-712 types. The generic offer, market and Merkle helpers stay in HashLib; only the SlhDsaPriceRatifierOffer type and the tree it is signed in live here.
library SlhDsaHashLib {
    /// @dev Returns the EIP-712 typehash of SetIsRootRatified(address maker,SlhDsaPriceRatifierOffer[2]...[2] offerTree,bool newIsRootRatified,uint128 nonce,uint256 deadline) with height levels.
    /// @dev Same as keccak256(bytes.concat("SetIsRootRatified(address maker,SlhDsaPriceRatifierOffer[2]...[2] offerTree,bool newIsRootRatified,uint128 nonce,uint256 deadline)", COLLATERAL_PARAMS_TYPE, MARKET_TYPE, SLH_DSA_PRICE_RATIFIER_OFFER_TYPE)), where SlhDsaPriceRatifierOffer encodes an Offer with an `allowedTaker` (address).
    /// @dev Reverts if height is greater than 20.
    function slhDsaPriceRatifierOfferTreeTypeHash(uint256 height) internal pure returns (bytes32) {
        if (height <= 10) {
            if (height == 0) return 0x6966e6bfe85a2624aa4aa184f6b81e729fd33e164932408621b17a98e3420f43;
            if (height == 1) return 0x45969f4a687d0d1bcb1cdaecc6c8772e47b8beee7a441c8df0a4dcc5ef8938a2;
            if (height == 2) return 0x54093a084435f5bf51006e1a6670e566e42a3c1e6acf4734132b760fdd104efb;
            if (height == 3) return 0x68ae4fa3f4989e4a4e702f05538ef9ae5cea0784ddd6e7f6bfbbfe138fb42a8c;
            if (height == 4) return 0x1492b661a196f05c695cf0432d26d8456ced2ee0397415dc9c30b4df0908bbe4;
            if (height == 5) return 0x0a0ae734bdd7595fc98c19848580a67969babbe743815b09a5e8a5a104950363;
            if (height == 6) return 0x833b4888b6933fae597d8263ba45d052bf0c173937c3ecf4d0b6f70bf9dbdb87;
            if (height == 7) return 0x05c59bbe4124ca7373a0bc25cf2ca6c8bd3ed126142bc225959b94c1ad2b2e93;
            if (height == 8) return 0x33333938937e7ce020d6c163aa801a217ae6a09d25a1d49345cddae59f691db6;
            if (height == 9) return 0x2c03fa7c4acb91d41649a7a3f65a3dfa1dde0a1497fc2be156a6f9a5e0cfbfa4;
            return 0x13c433a6099f404e22a8e02dc82f8f32768ab00f39c56b5f1b8629ae48e3c5ad;
        } else {
            if (height == 11) return 0xcda2d5be87194d8726de5287afa7814c37d096cdd262c4c62b168395fbc1632a;
            if (height == 12) return 0xf62bb3a64302e666d0f2211756e11a3455d91551d4bf74898ff595400c43d700;
            if (height == 13) return 0xcf5b6f7bf5d79bf2d01768918c58e424d6c261c2d4f9a26a75aa571583e0e754;
            if (height == 14) return 0x684f68649e4654fe76a97cdce95fb9f704a51b1e22132be50babf417f569fbe2;
            if (height == 15) return 0x358eb08cb4739f4288222bd900c64a8d8c60a99c883a200a2fe6b6cf99c030f1;
            if (height == 16) return 0x05e8e91958a19e81269ec77375e4a8d39ed32d3be92760afacd3ea4e68f64c41;
            if (height == 17) return 0xf033b5f65427ad94ee9a4ba04accda550ffbe753837a8f21014b16fe7846134c;
            if (height == 18) return 0xa97348fcd8dfc792dd1f0fe91a3bdcd9513a39975d757090a1643c1982f16b3d;
            if (height == 19) return 0x9d4e35cf11a7a3ba4562d3d4f554a01261904f1ed5e28a2dfcfb4c87954fb7b3;
            if (height == 20) return 0x23efe9050ec1f4e5728203dc9d8c5a52ba8fc0890c11611e4dc9d0bb6dfe07b0;
            revert HashLib.TreeTooHigh();
        }
    }

    /// @dev Computes the EIP-712 hash struct of a SlhDsaPriceRatifierOffer.
    function hashSlhDsaPriceRatifierOffer(Offer memory offer, address allowedTaker) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                SLH_DSA_PRICE_RATIFIER_OFFER_TYPEHASH,
                HashLib.hashMarket(offer.market),
                offer.buy,
                offer.maker,
                offer.start,
                offer.expiry,
                offer.tick,
                allowedTaker,
                offer.group,
                offer.callback,
                keccak256(offer.callbackData),
                offer.receiverIfMakerIsSeller,
                offer.ratifier,
                offer.reduceOnly,
                offer.maxUnits,
                offer.maxAssets,
                offer.continuousFeeCap
            )
        );
    }
}
