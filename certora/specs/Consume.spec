// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

import "MulDivAxioms.spec";

methods {
    function multicall(bytes[]) external => HAVOC_ALL DELETE;

    function consumed(address user, bytes32 group) external returns (uint128) envfree;
    function totalUnits(bytes32 id) external returns (uint128) envfree;

    // Summaries for complex internals irrelevant to consumed-mapping properties.
    function IdLib.toId(Midnight.Market memory) internal returns (bytes32) => NONDET;
    function UtilsLib.msb(uint128) internal returns (uint256) => NONDET;
    function TickLib.wExp(int256) internal returns (uint256) => NONDET;
    function isHealthy(Midnight.Market memory, bytes32, address) internal returns (bool) => NONDET;
    function settlementFee(bytes32, uint256) internal returns (uint256) => NONDET;

    // Deterministic TickLib.tickToPrice summary to be able to reference the price in the rules.
    function TickLib.tickToPrice(uint256 tick) internal returns (uint256) => summaryTickToPrice(tick);

    // mulDiv is a deterministic ghost; the rules below assume only the MulDiv.spec facts they need, via MulDivAxioms.spec.
    // A nondeterministic overflow flag overapproximates reverts.
    function UtilsLib.mulDivDown(uint256 x, uint256 y, uint256 d) internal returns (uint256) => summaryMulDivDown(x, y, d);
    function UtilsLib.mulDivUp(uint256 x, uint256 y, uint256 d) internal returns (uint256) => summaryMulDivUp(x, y, d);
}

definition WAD() returns uint256 = 10 ^ 18;

persistent ghost summaryTickToPrice(uint256) returns uint256;

function summaryMulDivDown(uint256 a, uint256 b, uint256 d) returns uint256 {
    bool overflow;
    if (overflow || d == 0) {
        revert();
    }
    return require_uint256(ghostMulDivDown(a, b, d));
}

function summaryMulDivUp(uint256 a, uint256 b, uint256 d) returns uint256 {
    bool overflow;
    if (overflow || d == 0) {
        revert();
    }
    return require_uint256(ghostMulDivUp(a, b, d));
}

//  Only setConsumed and take can modify the consumed mapping.
rule onlySetConsumedAndTakeChangeConsumed(env e, method f, calldataarg args, address user, bytes32 group) filtered { f -> f.selector != sig:setConsumed(bytes32, uint128, address).selector && f.selector != sig:take(Midnight.Offer, bytes, uint256, address, address, address, bytes).selector } {
    uint256 consumedBefore = consumed(user, group);

    f(e, args);

    assert consumed(user, group) == consumedBefore;
}

// Calling setConsumed only affects onBehalf's consumed value for the given group. No other (user, group) pair is modified.
rule setConsumedOnlyAffectsOnBehalf(env e, bytes32 group, uint128 amount, address onBehalf, address otherUser, bytes32 otherGroup) {
    uint256 otherConsumedBefore = consumed(otherUser, otherGroup);

    setConsumed(e, group, amount, onBehalf);

    // Any pair that is not (onBehalf, group) remains unchanged.
    assert (otherUser != onBehalf || otherGroup != group) => consumed(otherUser, otherGroup) == otherConsumedBefore;
}

// Calling take only affects the maker's consumed value for the offer's group. No other (user, group) pair is modified.
rule takeOnlyAffectsMakerConsumed(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData, address user, bytes32 group) {
    uint256 consumedBefore = consumed(user, group);

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    // Any pair that is not exactly (offer.maker, offer.group) must be unchanged.
    assert (user != offer.maker || group != offer.group) => consumed(user, group) == consumedBefore;
}

// The consumed mapping is non-decreasing: no function can decrease consumed[user][group].
rule consumeNonDecreasing(env e, method f, calldataarg args, address user, bytes32 group) {
    uint256 consumedBefore = consumed(user, group);

    f(e, args);

    assert consumed(user, group) >= consumedBefore;
}

// After a successful take, consumed[offer.maker][offer.group] does not exceed the effective max.
rule takeConsumedBoundedByMax(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert offer.maxAssets > 0 => consumed(offer.maker, offer.group) <= offer.maxAssets;
    assert offer.maxAssets == 0 => consumed(offer.maker, offer.group) <= offer.maxUnits;
}

// After a successful take in units mode, the change in consumed equals the units taken.
rule takeConsumedDeltaUnits(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxAssets == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert consumed(offer.maker, offer.group) == consumedBefore + units;
}

// After a successful take in assets mode, the change in consumed equals the buyer assets for a buy offer and the seller assets for a sell offer.
rule takeConsumedDeltaAssets(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxUnits == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    uint256 buyerAssets;
    uint256 sellerAssets;
    buyerAssets, sellerAssets = take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert offer.buy => consumed(offer.maker, offer.group) == consumedBefore + buyerAssets;
    assert !offer.buy => consumed(offer.maker, offer.group) == consumedBefore + sellerAssets;
}

// If consumed[offer.maker][offer.group] is already at or above maxUnits before a take in units mode, it remains unchanged.
rule takeConsumedAtMaxUnchangedUnits(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxAssets == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert consumedBefore >= offer.maxUnits => consumed(offer.maker, offer.group) == consumedBefore;
}

// If consumed is already at or above maxAssets before a take in assets mode, it remains unchanged.
rule takeConsumedAtMaxUnchangedAssets(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxUnits == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert consumedBefore >= offer.maxAssets => consumed(offer.maker, offer.group) == consumedBefore;
}

// A fully-consumed offer in units mode only allows no-op takes.
rule fullyConsumedOfferRevertsOnNonTrivialTake(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxAssets == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    require offer.maxUnits > 0 && consumedBefore >= offer.maxUnits, "assume the offer is fully consumed";

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    // If take does not revert, its input has to be zero.
    assert units == 0;
}

// A fully-consumed offer in assets mode only allows takes that add zero assets to consumed.
rule fullyConsumedAssetsOfferOnlyAllowsZeroCountedAssets(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxUnits == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    require consumedBefore >= offer.maxAssets, "assume the offer is fully consumed";

    uint256 buyerAssets;
    uint256 sellerAssets;
    buyerAssets, sellerAssets = take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    // If take does not revert, the assets that count towards maxAssets have to be zero.
    assert offer.buy => buyerAssets == 0;
    assert !offer.buy => sellerAssets == 0;
}

// A fully-consumed offer in assets mode only allows takes of units that are worth less than one asset at the offer price.
// For a sell offer, the assets are rounded up, thus the units or the offer price have to be zero.
// This rule has no counterpart in units mode: there, fullyConsumedOfferRevertsOnNonTrivialTake already shows that the units are zero.
rule fullyConsumedAssetsOfferOnlyAllowsUnitsWorthLessThanOneAsset(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes takerCallbackData) {
    require offer.maxUnits == 0;

    uint256 consumedBefore = consumed(offer.maker, offer.group);

    require consumedBefore >= offer.maxAssets, "assume the offer is fully consumed";

    uint256 offerPrice = summaryTickToPrice(offer.tick);
    require axiomMathMulDivDownTightBound(units, offerPrice, WAD()), "axiom";
    require axiomMathMulDivUpRoundsUp(units, offerPrice, WAD()), "axiom";

    take(e, offer, ratifierData, units, taker, receiver, takerCallback, takerCallbackData);

    assert offer.buy => units * offerPrice < WAD();
    assert !offer.buy => units * offerPrice == 0;
}
