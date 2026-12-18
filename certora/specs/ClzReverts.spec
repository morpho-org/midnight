// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

using Utils as Utils;

methods {
    function multicall(bytes[]) external => HAVOC_ALL DELETE;

    function liquidationLocked(bytes32, address) external returns (bool) envfree;
    function Utils.hashMarket(Midnight.Market) external returns (bytes32) envfree;
    function IdLib.toId(Midnight.Market memory market) internal returns (bytes32) => summaryToId(market);
    function IdLib.storeInCode(Midnight.Market memory) internal returns (address) => NONDET;
    function TickLib.tickToPrice(uint256) internal returns (uint256) => NONDET;
    function UtilsLib.msb(uint128) internal returns (uint256) => revertOnClz();

    // Assume the collateral transfer succeeds.
    function SafeTransferLib.safeTransfer(address, address, uint256) internal => NONDET;
}

function summaryToId(Midnight.Market market) returns bytes32 {
    return Utils.hashMarket(market);
}

// CVL has no CLZ opcode hook. UtilsLib.msb unconditionally executes the only CLZ in Midnight.
function revertOnClz() returns uint256 {
    if (true) {
        revert();
    }
    return 0;
}

// Assume no reentrancy. A seller callback could otherwise repay before take checks
// health, leaving the buyer with credit backed by withdrawable units.
weak invariant noCreditOrDebt(bytes32 id, address user)
    currentContract.position[id][user].credit == 0 && currentContract.position[id][user].debt == 0 && !liquidationLocked(id, user)
    {
        preserved take(Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiver, address takerCallback, bytes data) with (env e) {
            // Even when tracking the buyer, the seller starts unlocked and has no credit to sell.
            requireInvariant noCreditOrDebt(Utils.hashMarket(offer.market), offer.buy ? taker : offer.maker);
        }
    }

rule withdrawCollateralWithoutDebt(env e, Midnight.Market market, uint256 collateralIndex, uint256 assets, address onBehalf, address receiver) {
    bytes32 id = Utils.hashMarket(market);
    require e.msg.value == 0;
    require onBehalf == e.msg.sender || currentContract.isAuthorized[onBehalf][e.msg.sender];
    require currentContract.marketState[id].tickSpacing > 0;
    require collateralIndex < market.collateralParams.length;
    require assets <= currentContract.position[id][onBehalf].collateral[collateralIndex];
    require currentContract.position[id][onBehalf].debt == 0;

    withdrawCollateral@withrevert(e, market, collateralIndex, assets, onBehalf, receiver);

    assert !lastReverted;
}
