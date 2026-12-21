// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

using Utils as Utils;
using Havoc as havocCallback;

methods {
    function multicall(bytes[]) external => HAVOC_ALL DELETE;

    function liquidationLocked(bytes32, address) external returns (bool) envfree;
    function Utils.hashMarket(Midnight.Market) external returns (bytes32) envfree;
    function IdLib.toId(Midnight.Market memory market) internal returns (bytes32) => summaryToId(market);
    function IdLib.storeInCode(Midnight.Market memory) internal returns (address) => NONDET;
    function TickLib.tickToPrice(uint256) internal returns (uint256) => NONDET;
    function UtilsLib.msb(uint128) internal returns (uint256) => revertOnClz();

    function _.havocAll() external => HAVOC_ALL;
    function SafeTransferLib.safeTransfer(address, address, uint256) internal => successfulTransfer();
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

// Allow token reentrancy even when assuming the outbound transfer succeeds.
function successfulTransfer() {
    env e;
    address token;
    havocCallback.callHavoc@withrevert(e, token);
    require !lastReverted;
}

// A take can create debt before its callbacks. Once unlocked, the seller must
// pass isHealthy, which cannot succeed with debt when CLZ reverts.
strong invariant lockedOrNoDebt(bytes32 id, address user)
    liquidationLocked(id, user) || currentContract.position[id][user].debt == 0
    {
        preserved onTransactionBoundary with (env e) {
            require !liquidationLocked(id, user), "liquidationLockClearedAtBoundary in NoDebtWithoutCollateral.spec";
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
