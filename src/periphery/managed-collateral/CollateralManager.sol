// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {IMidnight, Market, CollateralParams} from "../../interfaces/IMidnight.sol";
import {WAD, ORACLE_PRICE_SCALE, TIME_TO_MAX_LIF, maxLif} from "../../libraries/ConstantsLib.sol";
import {IdLib} from "../../libraries/IdLib.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {SafeApproveLib} from "../libraries/SafeApproveLib.sol";
import {ICollateralManager, LockedPosition} from "./interfaces/ICollateralManager.sol";
import {IManagedCollateral} from "./interfaces/IManagedCollateral.sol";
import {IManagedOracle} from "./interfaces/IManagedOracle.sol";
import {ManagedCollateral} from "./ManagedCollateral.sol";
import {ManagedOracle} from "./ManagedOracle.sol";

/// @dev Manages a collateral token for which only an operator can settle positions on Midnight.
/// @dev Borrowers own their Midnight position, so they can use bundles. The manager never needs an authorization on Midnight: it settles positions through liquidate only.
///
/// MARKETS
/// @dev Settlements expect markets where:
/// - The only collateral is the token of this contract, with its oracle, and with LLTV < 1.
/// - The enter gate and the liquidator gate are this contract. Otherwise any account can increase its debt, and anyone can liquidate.
/// - The rcfThreshold is type(uint256).max. Otherwise the recovery close factor can make partial settlements revert.
/// @dev Market creation is permissionless, so lenders should check this before lending.
///
/// TOKEN
/// @dev The total supply should match the underlying collateral. The operator mints to a borrower when its underlying collateral comes in, and settlements burn the seized tokens.
/// @dev Borrowers return their tokens by sending them to this contract. The operator burns them when the underlying collateral goes out.
/// @dev Tokens can always be sent to this contract. Otherwise, borrowers can only send them to the bundles, the bundles to Midnight, and Midnight to the bundles, to move collateral between markets.
/// @dev In particular:
/// - Borrowers can't supply collateral to Midnight directly, because they could supply it on behalf of another borrower.
/// - Borrowers can't withdraw their collateral to their own address: they should withdraw it to this contract.
/// @dev The token doesn't track who returned it, or who withdrew it. This can be read from the events of Midnight.
///
/// BUNDLES
/// @dev To keep the tokens of a borrower in its own positions, a bundle should be allowed only if the collateral that it supplies:
/// - Is supplied on behalf of its caller.
/// - Comes from its caller or from the collateral of its caller, during the call. In particular, a bundle should never supply tokens that it already holds.
/// @dev Tokens that a borrower sends to a bundle without using it are lost, and can't be burned.
///
/// SETTLEMENTS
/// @dev Before preparing a settlement, the operator should lock the position, and then read its locked collateral. The borrower can still withdraw collateral before the lock.
/// @dev The debt of a locked position can't increase, and its collateral can't be withdrawn below the locked collateral. The borrower can still repay and supply collateral, so a settlement uses the position at the time of the settlement.
/// @dev If the borrower repays all its debt, Midnight can't liquidate it, so its tokens can only be burned once the borrower has returned them. If their underlying collateral is already gone, the borrower should not be allowed to borrow again before that. Otherwise these tokens would back its new debt.
///
/// LOCKS
/// @dev Midnight decreases the collateral of a position before sending the tokens. So a transfer from Midnight is refused if a locked position has less collateral than its locked collateral, no matter who withdraws.
/// @dev What is left after a settlement stays locked. If all the collateral is seized, the position is unlocked.
/// @dev Transfers from Midnight read all the locked positions, so too many of them would make all withdrawals and settlements run out of gas. The operator should keep them few, and unlock them when they are not needed anymore.
///
/// SETTLEMENT AMOUNTS
/// @dev A settlement seizes and burns seizedAssets tokens, and repays up to maxRepaid units of debt. The oracle price is set for the duration of the liquidation only, such that seizedAssets are worth maxRepaid (up to LIF).
/// @dev Bad debt is realized like in any liquidation on Midnight: it is the debt not covered by all the collateral of the position, valued at the settlement price. If all the collateral is seized, it is exactly the debt not covered by maxRepaid.
/// @dev In particular, seizing a part of the collateral at a price at which the collateral doesn't cover the debt also realizes bad debt for the collateral that is not seized. It is not recovered if this collateral is later seized at a higher price.
/// @dev Midnight can only liquidate unhealthy positions before maturity. This caps the units that a partial settlement can repay to roughly seizedAssets / collateral * debt / (LLTV * LIF).
/// @dev The part of maxRepaid that is not used to repay is left to the operator.
///
/// ROLES
/// @dev The owner can set the owner, the operator and the bundles.
/// @dev The operator can set the borrowers, mint and burn tokens, and lock and settle positions. It is trusted by lenders, notably to choose the minted amounts and the settlement amounts honestly: it can realize bad debt with a low maxRepaid.
///
/// @dev Inherits the token safety requirements of Midnight (see Midnight.sol).
contract CollateralManager is ICollateralManager {
    using UtilsLib for uint256;

    address public immutable MIDNIGHT;
    address public immutable TOKEN;
    address public immutable ORACLE;

    address public owner;
    address public operator;
    mapping(address bundle => bool) public isBundle;
    mapping(address account => bool) public isBorrower;
    LockedPosition[] public lockedPositions;

    /// @dev The base oracle should return the price of the token in the loan token, with the scale expected by Midnight. So one manager is needed per type of collateral and loan token.
    /// @dev The decimals should be consistent with the base oracle.
    constructor(
        address _midnight,
        address _baseOracle,
        string memory _name,
        string memory _symbol,
        uint8 _decimals,
        address _owner,
        address _operator
    ) {
        MIDNIGHT = _midnight;
        TOKEN = address(new ManagedCollateral(_name, _symbol, _decimals));
        ORACLE = address(new ManagedOracle(_baseOracle));
        owner = _owner;
        operator = _operator;
        emit Constructor(_owner, _operator, _midnight, _baseOracle, TOKEN, ORACLE);
    }

    /// OWNER FUNCTIONS ///

    function setOwner(address newOwner) external {
        require(msg.sender == owner, OnlyOwner());
        owner = newOwner;
        emit SetOwner(newOwner);
    }

    function setOperator(address newOperator) external {
        require(msg.sender == owner, OnlyOwner());
        operator = newOperator;
        emit SetOperator(newOperator);
    }

    /// @dev See BUNDLES section above.
    function setIsBundle(address bundle, bool newIsBundle) external {
        require(msg.sender == owner, OnlyOwner());
        isBundle[bundle] = newIsBundle;
        emit SetIsBundle(bundle, newIsBundle);
    }

    /// OPERATOR FUNCTIONS ///

    /// @dev Only borrowers can increase their debt.
    function setIsBorrower(address account, bool newIsBorrower) external {
        require(msg.sender == operator, OnlyOperator());
        isBorrower[account] = newIsBorrower;
        emit SetIsBorrower(account, newIsBorrower);
    }

    function mint(address borrower, uint256 assets) external {
        require(msg.sender == operator, OnlyOperator());
        emit Mint(borrower, assets);
        IManagedCollateral(TOKEN).mint(borrower, assets);
    }

    /// @dev Burns tokens held by this contract.
    function burn(uint256 assets) external {
        require(msg.sender == operator, OnlyOperator());
        emit Burn(assets);
        IManagedCollateral(TOKEN).burn(assets);
    }

    /// @dev Stops the borrower from increasing its debt on all markets, and locks the collateral of its position.
    /// @dev Locking a position again updates its locked collateral.
    function lock(bytes32 id, address borrower) external {
        require(msg.sender == operator, OnlyOperator());
        isBorrower[borrower] = false;
        emit SetIsBorrower(borrower, false);

        uint256 collateral = IMidnight(MIDNIGHT).collateral(id, borrower, 0);
        uint256 index = lockIndex(id, borrower);
        if (index == lockedPositions.length) lockedPositions.push();
        lockedPositions[index] = LockedPosition({id: id, borrower: borrower, collateral: collateral});
        emit Lock(id, borrower, collateral);
    }

    /// @dev Doesn't allow the borrower to increase its debt again.
    function unlock(bytes32 id, address borrower) external {
        require(msg.sender == operator, OnlyOperator());
        uint256 index = lockIndex(id, borrower);
        require(index < lockedPositions.length, NotLocked());
        removeLock(index);
    }

    /// @dev Seizes and burns seizedAssets from the borrower's position, and repays up to maxRepaid units of its debt.
    /// @dev If seizedAssets is type(uint256).max, all the collateral is seized. Without it, the borrower could supply collateral just before a settlement of all its collateral, so that some is left.
    /// @dev Pulls maxRepaid loan tokens from the operator, and sends back what is not used to repay.
    /// @dev Returns the repaid units and the realized bad debt.
    function settle(Market calldata market, address borrower, uint256 seizedAssets, uint256 maxRepaid)
        external
        returns (uint256, uint256)
    {
        require(msg.sender == operator, OnlyOperator());
        CollateralParams calldata collateralParam = market.collateralParams[0];
        require(collateralParam.token == TOKEN && collateralParam.oracle == ORACLE, InconsistentMarket());

        bytes32 id = IdLib.toId(market);
        uint256 debt = IMidnight(MIDNIGHT).debt(id, borrower);
        uint256 collateral = IMidnight(MIDNIGHT).collateral(id, borrower, 0);
        if (seizedAssets == type(uint256).max) seizedAssets = collateral;
        (uint256 price, bool postMaturityMode) =
            settlementPrice(collateralParam, market.maturity, debt, collateral, seizedAssets, maxRepaid);

        uint256 index = lockIndex(id, borrower);
        if (index < lockedPositions.length) {
            if (seizedAssets == collateral) removeLock(index);
            else lockedPositions[index].collateral = collateral - seizedAssets;
        }

        SafeTransferLib.safeTransferFrom(market.loanToken, msg.sender, address(this), maxRepaid);
        SafeApproveLib.forceApproveMax(market.loanToken, MIDNIGHT);

        IManagedOracle(ORACLE).startSettlement(price);
        (, uint256 repaidUnits) = IMidnight(MIDNIGHT)
            .liquidate(market, 0, seizedAssets, 0, borrower, postMaturityMode, address(this), address(0), "");
        IManagedOracle(ORACLE).endSettlement();
        IManagedCollateral(TOKEN).burn(seizedAssets);

        uint256 badDebt = debt - repaidUnits - IMidnight(MIDNIGHT).debt(id, borrower);
        emit Settle(id, borrower, seizedAssets, maxRepaid, repaidUnits, badDebt);

        SafeTransferLib.safeTransfer(market.loanToken, msg.sender, maxRepaid - repaidUnits);

        return (repaidUnits, badDebt);
    }

    /// VIEW FUNCTIONS ///

    /// @dev See TOKEN and LOCKS sections above.
    function canTransfer(address from, address to) external view returns (bool) {
        if (from == MIDNIGHT) {
            for (uint256 i = 0; i < lockedPositions.length; i++) {
                LockedPosition storage position = lockedPositions[i];
                uint256 collateral = IMidnight(MIDNIGHT).collateral(position.id, position.borrower, 0);
                if (collateral < position.collateral) return false;
            }
        }
        if (to == address(this)) return true;
        if (isBundle[from]) return to == MIDNIGHT;
        return isBundle[to];
    }

    function canIncreaseCredit(address) external pure returns (bool) {
        return true;
    }

    function canIncreaseDebt(address account) external view returns (bool) {
        return isBorrower[account];
    }

    function canLiquidate(address account) external view returns (bool) {
        return account == address(this);
    }

    /// INTERNAL FUNCTIONS ///

    /// @dev Returns the number of locked positions if the position is not locked.
    function lockIndex(bytes32 id, address borrower) internal view returns (uint256 index) {
        while (
            index < lockedPositions.length
                && (lockedPositions[index].id != id || lockedPositions[index].borrower != borrower)
        ) index++;
    }

    function removeLock(uint256 index) internal {
        emit Unlock(lockedPositions[index].id, lockedPositions[index].borrower);
        lockedPositions[index] = lockedPositions[lockedPositions.length - 1];
        lockedPositions.pop();
    }

    /// @dev Returns the oracle price and the liquidation mode with which liquidating seizedAssets repays min(maxRepaid, debt).
    /// @dev Before maturity, the price is capped to the highest price at which the position is unhealthy.
    function settlementPrice(
        CollateralParams calldata collateralParam,
        uint256 maturity,
        uint256 debt,
        uint256 collateral,
        uint256 seizedAssets,
        uint256 maxRepaid
    ) internal view returns (uint256, bool) {
        uint256 units = UtilsLib.min(maxRepaid, debt);
        uint256 _maxLif = maxLif(collateralParam.lltv, collateralParam.liquidationCursor);
        uint256 price = priceToRepay(units, seizedAssets, _maxLif);
        uint256 maxUnhealthyPrice =
            debt.mulDivUp(WAD, collateralParam.lltv).mulDivUp(ORACLE_PRICE_SCALE, collateral).zeroFloorSub(1);
        if (price <= maxUnhealthyPrice) return (price, false);
        if (block.timestamp <= maturity) return (maxUnhealthyPrice, false);
        uint256 lif = UtilsLib.min(_maxLif, WAD + (_maxLif - WAD) * (block.timestamp - maturity) / TIME_TO_MAX_LIF);
        return (priceToRepay(units, seizedAssets, lif), true);
    }

    /// @dev Midnight rounds the repaid units up twice, so rounding down twice here makes it repay exactly units (if assets < ORACLE_PRICE_SCALE).
    function priceToRepay(uint256 units, uint256 assets, uint256 lif) internal pure returns (uint256) {
        return units.mulDivDown(lif, WAD).mulDivDown(ORACLE_PRICE_SCALE, assets);
    }
}
