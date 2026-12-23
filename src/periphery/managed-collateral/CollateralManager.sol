// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {IMidnight, Market, CollateralParams} from "../../interfaces/IMidnight.sol";
import {WAD, ORACLE_PRICE_SCALE, TIME_TO_MAX_LIF, maxLif} from "../../libraries/ConstantsLib.sol";
import {IdLib} from "../../libraries/IdLib.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {SafeApproveLib} from "../libraries/SafeApproveLib.sol";
import {ICollateralManager} from "./interfaces/ICollateralManager.sol";
import {IManagedOracle} from "./interfaces/IManagedOracle.sol";
import {IManagedCollateral} from "./interfaces/IManagedCollateral.sol";
import {ManagedOracle} from "./ManagedOracle.sol";
import {ManagedCollateral} from "./ManagedCollateral.sol";

/// @dev Manages collateral tokens for which only an operator can settle positions on Midnight.
/// @dev Borrowers own their Midnight position, so they can use bundles. The manager never needs an authorization on Midnight: it settles positions through liquidate only.
///
/// SLOTS
/// @dev A slot is a token and its oracle. It is assigned to a single borrower, once.
/// @dev Markets can't be changed after their creation, so slots should be created and listed before being assigned.
/// @dev To roll between two markets, the borrower's slot should be listed in both.
///
/// MARKETS
/// @dev Settlements expect markets where:
/// - All the collaterals are slots of this contract, with their oracle, and with LLTV < 1.
/// - The enter gate and the liquidator gate are this contract. Otherwise a frozen borrower can increase its debt, and anyone can liquidate.
/// - The rcfThreshold is type(uint256).max. Otherwise the recovery close factor can make partial settlements revert.
/// @dev Market creation is permissionless, so lenders should check this before lending.
///
/// SUPPLY
/// @dev The supply of a token never exceeds the issuance cap of its borrower, which is set by the operator.
/// @dev Tokens are minted to their borrower, and can then only be transferred to Midnight, the bundles and this contract. So a borrower can't withdraw its collateral to its own address: it should withdraw it to this contract, for the operator to release it.
/// @dev A borrower can still supply its tokens on behalf of another account that authorized it on Midnight. This account can increase its debt only if it has a slot too.
/// @dev Settlement prices don't take into account the other collaterals that a position can have as a result.
///
/// FREEZE
/// @dev The operator should freeze the borrower before preparing a settlement, and unfreeze it after the settlement.
/// @dev When an account is frozen, it can't increase its debt, and its token can only be transferred to this contract. In particular, its collateral can't increase until the settlement.
/// @dev A frozen borrower can still repay, so settlements use the debt at the time of the settlement.
/// @dev If a frozen borrower repays all its debt, there is nothing left to settle. The borrower can then withdraw its collateral to this contract, for the operator to release it.
///
/// SETTLEMENTS
/// @dev A settlement seizes and burns seizedAssets tokens, and repays up to maxRepaid units of debt. The oracle price is set for the duration of the liquidation only, such that seizedAssets are worth maxRepaid (up to LIF).
/// @dev Bad debt is realized like in any liquidation on Midnight: it is the debt not covered by all the collateral of the position, valued at the settlement price. If all the collateral is seized, it is exactly the debt not covered by maxRepaid.
/// @dev In particular, seizing a part of the collateral at a price at which the collateral doesn't cover the debt also realizes bad debt for the collateral that is not seized. It is not recovered if this collateral is later seized at a higher price.
/// @dev Midnight can only liquidate unhealthy positions before maturity. This caps the units that a partial settlement can repay to roughly seizedAssets / collateral * debt / (LLTV * LIF).
/// @dev The part of maxRepaid that is not used to repay is left to the operator.
///
/// ROLES
/// @dev The owner can set the owner, the operator and the bundles, and create slots.
/// @dev The operator can assign slots, set the issuance caps, release tokens, freeze accounts and settle positions. It is trusted by lenders, notably to choose the issuance caps and the settlement amounts honestly: it can realize bad debt with a low maxRepaid.
///
/// @dev Inherits the token safety requirements of Midnight (see Midnight.sol).
contract CollateralManager is ICollateralManager {
    using UtilsLib for uint256;

    address public immutable MIDNIGHT;
    address public immutable BASE_ORACLE;
    uint8 public immutable DECIMALS;

    address public owner;
    address public operator;
    mapping(address bundle => bool) public isBundle;
    mapping(address token => address) public oracleOf;
    mapping(address token => address) public borrowerOf;
    mapping(address borrower => address) public tokenOf;
    mapping(address borrower => uint256) public issuanceCap;
    mapping(address account => bool) public isFrozen;

    /// @dev The base oracle should return the price of the collateral tokens in the loan token, with the scale expected by Midnight. So one manager is needed per type of collateral and loan token.
    /// @dev The decimals should be consistent with the base oracle.
    constructor(address _midnight, address _baseOracle, uint8 _decimals, address _owner, address _operator) {
        MIDNIGHT = _midnight;
        BASE_ORACLE = _baseOracle;
        DECIMALS = _decimals;
        owner = _owner;
        operator = _operator;
        emit Constructor(_owner, _operator, _midnight, _baseOracle, _decimals);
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

    /// @dev Bundles that move collateral should be allowed to receive the tokens.
    function setIsBundle(address bundle, bool newIsBundle) external {
        require(msg.sender == owner, OnlyOwner());
        isBundle[bundle] = newIsBundle;
        emit SetIsBundle(bundle, newIsBundle);
    }

    /// @dev Returns the token and the oracle of the slot.
    function createSlot(string calldata name, string calldata symbol) external returns (address, address) {
        require(msg.sender == owner, OnlyOwner());
        address token = address(new ManagedCollateral(name, symbol, DECIMALS));
        address oracle = address(new ManagedOracle(BASE_ORACLE));
        oracleOf[token] = oracle;
        emit CreateSlot(token, oracle, name, symbol);
        return (token, oracle);
    }

    /// OPERATOR FUNCTIONS ///

    function assignSlot(address token, address borrower) external {
        require(msg.sender == operator, OnlyOperator());
        require(oracleOf[token] != address(0), UnknownToken());
        require(borrowerOf[token] == address(0), TokenAlreadyAssigned());
        require(tokenOf[borrower] == address(0), BorrowerAlreadyAssigned());
        borrowerOf[token] = borrower;
        tokenOf[borrower] = token;
        emit AssignSlot(token, borrower);
    }

    /// @dev To decrease the issuance cap below the supply, tokens should be burned through release or settle.
    function setIssuanceCap(address borrower, uint256 newIssuanceCap) external {
        require(msg.sender == operator, OnlyOperator());
        require(tokenOf[borrower] != address(0), UnknownBorrower());
        require(newIssuanceCap >= IManagedCollateral(tokenOf[borrower]).totalSupply(), IssuanceCapTooLow());
        issuanceCap[borrower] = newIssuanceCap;
        emit SetIssuanceCap(borrower, newIssuanceCap);
    }

    /// @dev Burns tokens and decreases the issuance cap by the same amount.
    /// @dev Tokens held by Midnight can't be released, because they might be used as collateral.
    function release(address borrower, address from, uint256 assets) external {
        require(msg.sender == operator, OnlyOperator());
        require(tokenOf[borrower] != address(0), UnknownBorrower());
        require(from != MIDNIGHT, CannotReleaseFromMidnight());
        issuanceCap[borrower] -= assets;
        emit Release(borrower, from, assets);
        IManagedCollateral(tokenOf[borrower]).burn(from, assets);
    }

    function setIsFrozen(address account, bool newIsFrozen) external {
        require(msg.sender == operator, OnlyOperator());
        isFrozen[account] = newIsFrozen;
        emit SetIsFrozen(account, newIsFrozen);
    }

    /// @dev Seizes seizedAssets from the borrower's position, and repays up to maxRepaid units of its debt.
    /// @dev Pulls maxRepaid loan tokens from the operator, and sends back what is not used to repay.
    /// @dev Both the borrower and the account to which the token is assigned should be frozen. They are the same unless tokens were supplied on behalf of another account.
    /// @dev Returns the repaid units and the realized bad debt.
    function settle(
        Market calldata market,
        uint256 collateralIndex,
        address borrower,
        uint256 seizedAssets,
        uint256 maxRepaid
    ) external returns (uint256, uint256) {
        require(msg.sender == operator, OnlyOperator());
        address token = market.collateralParams[collateralIndex].token;
        address oracle = market.collateralParams[collateralIndex].oracle;
        address assignee = borrowerOf[token];
        require(assignee != address(0), UnknownToken());
        require(oracle == oracleOf[token], InconsistentOracle());
        require(isFrozen[borrower] && isFrozen[assignee], NotFrozen());

        bytes32 id = IdLib.toId(market);
        uint256 debt = IMidnight(MIDNIGHT).debt(id, borrower);
        uint256 collateral = IMidnight(MIDNIGHT).collateral(id, borrower, collateralIndex);
        (uint256 price, bool postMaturityMode) = settlementPrice(
            market.collateralParams[collateralIndex], market.maturity, debt, collateral, seizedAssets, maxRepaid
        );

        SafeTransferLib.safeTransferFrom(market.loanToken, msg.sender, address(this), maxRepaid);
        SafeApproveLib.forceApproveMax(market.loanToken, MIDNIGHT);

        IManagedOracle(oracle).startSettlement(price);
        (, uint256 repaidUnits) = IMidnight(MIDNIGHT)
            .liquidate(
                market, collateralIndex, seizedAssets, 0, borrower, postMaturityMode, address(this), address(0), ""
            );
        IManagedOracle(oracle).endSettlement();

        uint256 badDebt = debt - repaidUnits - IMidnight(MIDNIGHT).debt(id, borrower);

        issuanceCap[assignee] -= seizedAssets;
        emit Settle(id, borrower, token, seizedAssets, maxRepaid, repaidUnits, badDebt);

        IManagedCollateral(token).burn(address(this), seizedAssets);
        SafeTransferLib.safeTransfer(market.loanToken, msg.sender, maxRepaid - repaidUnits);

        return (repaidUnits, badDebt);
    }

    /// BORROWER FUNCTIONS ///

    /// @dev Mints tokens to the borrower, up to its issuance cap.
    function mint(address borrower, uint256 assets) external {
        require(msg.sender == borrower || msg.sender == operator, OnlyBorrowerOrOperator());
        address token = tokenOf[borrower];
        require(token != address(0), UnknownBorrower());
        require(IManagedCollateral(token).totalSupply() + assets <= issuanceCap[borrower], IssuanceCapTooLow());
        emit Mint(msg.sender, borrower, assets);
        IManagedCollateral(token).mint(borrower, assets);
    }

    /// VIEW FUNCTIONS ///

    function canTransfer(address token, address to) external view returns (bool) {
        address borrower = borrowerOf[token];
        if (isFrozen[borrower]) return to == address(this);
        return to == MIDNIGHT || to == address(this) || isBundle[to];
    }

    function canIncreaseCredit(address) external pure returns (bool) {
        return true;
    }

    function canIncreaseDebt(address account) external view returns (bool) {
        return tokenOf[account] != address(0) && !isFrozen[account];
    }

    function canLiquidate(address account) external view returns (bool) {
        return account == address(this);
    }

    /// INTERNAL FUNCTIONS ///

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
