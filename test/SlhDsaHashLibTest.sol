// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {Test} from "../lib/forge-std/src/Test.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {SlhDsaHashLib, SLH_DSA_PRICE_RATIFIER_OFFER_TYPEHASH} from "../src/ratifiers/libraries/SlhDsaHashLib.sol";
import {COLLATERAL_PARAMS_TYPE, MARKET_TYPE} from "./HashLibTest.sol";

bytes constant SLH_DSA_PRICE_RATIFIER_OFFER_TYPE =
    "SlhDsaPriceRatifierOffer(Market market,bool buy,address maker,uint256 start,uint256 expiry,uint256 tick,address allowedTaker,bytes32 group,address callback,bytes callbackData,address receiverIfMakerIsSeller,address ratifier,bool reduceOnly,uint128 maxUnits,uint128 maxAssets,uint256 continuousFeeCap)";

contract SlhDsaHashLibTest is Test {
    function repeat(string memory str, uint256 n) internal pure returns (string memory) {
        bytes memory result;
        for (uint256 i = 0; i < n; i++) {
            result = bytes.concat(result, bytes(str));
        }
        return string(result);
    }

    function testSlhDsaPriceRatifierOfferTypeHash() public pure {
        assertEq(
            SLH_DSA_PRICE_RATIFIER_OFFER_TYPEHASH,
            keccak256(bytes.concat(SLH_DSA_PRICE_RATIFIER_OFFER_TYPE, COLLATERAL_PARAMS_TYPE, MARKET_TYPE))
        );
    }

    function testSlhDsaPriceRatifierOfferTreeTypeHashes() public pure {
        for (uint256 height = 0; height <= 20; height++) {
            assertEq(
                SlhDsaHashLib.slhDsaPriceRatifierOfferTreeTypeHash(height),
                keccak256(
                    bytes.concat(
                        "SetIsRootRatified(address maker,SlhDsaPriceRatifierOffer",
                        bytes(repeat("[2]", height)),
                        " offerTree,bool newIsRootRatified,uint128 nonce,uint256 deadline)",
                        COLLATERAL_PARAMS_TYPE,
                        MARKET_TYPE,
                        SLH_DSA_PRICE_RATIFIER_OFFER_TYPE
                    )
                )
            );
        }
    }

    /// forge-config: default.allow_internal_expect_revert = true
    function testSlhDsaPriceRatifierOfferTreeTypeHashInvalidHeight(uint256 height) public {
        height = bound(height, 21, type(uint256).max);
        vm.expectRevert(HashLib.TreeTooHigh.selector);
        SlhDsaHashLib.slhDsaPriceRatifierOfferTreeTypeHash(height);
    }
}
