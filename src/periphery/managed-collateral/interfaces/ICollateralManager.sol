// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {Market} from "../../../interfaces/IMidnight.sol";
import {IEnterGate, ILiquidatorGate} from "../../../interfaces/IGate.sol";

interface ICollateralManager is IEnterGate, ILiquidatorGate {
    /// ERRORS ///
    error BorrowerAlreadyAssigned();
    error CannotReleaseFromMidnight();
    error InconsistentOracle();
    error IssuanceCapTooLow();
    error NotFrozen();
    error OnlyBorrowerOrOperator();
    error OnlyOperator();
    error OnlyOwner();
    error TokenAlreadyAssigned();
    error UnknownBorrower();
    error UnknownToken();

    /// EVENTS ///
    event AssignSlot(address indexed token, address indexed borrower);
    event Constructor(
        address indexed owner, address indexed operator, address midnight, address baseOracle, uint8 decimals
    );
    event CreateSlot(address indexed token, address indexed oracle, string name, string symbol);
    event Mint(address indexed caller, address indexed borrower, uint256 assets);
    event Release(address indexed borrower, address indexed from, uint256 assets);
    event SetIsBundle(address indexed bundle, bool newIsBundle);
    event SetIsFrozen(address indexed account, bool newIsFrozen);
    event SetIssuanceCap(address indexed borrower, uint256 newIssuanceCap);
    event SetOperator(address indexed newOperator);
    event SetOwner(address indexed newOwner);
    event Settle(
        bytes32 indexed id,
        address indexed borrower,
        address indexed token,
        uint256 seizedAssets,
        uint256 maxRepaid,
        uint256 repaidUnits,
        uint256 badDebt
    );

    /// STORAGE GETTERS ///
    function MIDNIGHT() external view returns (address);
    function BASE_ORACLE() external view returns (address);
    function DECIMALS() external view returns (uint8);
    function owner() external view returns (address);
    function operator() external view returns (address);
    function isBundle(address bundle) external view returns (bool);
    function oracleOf(address token) external view returns (address);
    function borrowerOf(address token) external view returns (address);
    function tokenOf(address borrower) external view returns (address);
    function issuanceCap(address borrower) external view returns (uint256);
    function isFrozen(address account) external view returns (bool);

    /// OWNER FUNCTIONS ///
    function setOwner(address newOwner) external;
    function setOperator(address newOperator) external;
    function setIsBundle(address bundle, bool newIsBundle) external;
    function createSlot(string calldata name, string calldata symbol) external returns (address, address);

    /// OPERATOR FUNCTIONS ///
    function assignSlot(address token, address borrower) external;
    function setIssuanceCap(address borrower, uint256 newIssuanceCap) external;
    function release(address borrower, address from, uint256 assets) external;
    function setIsFrozen(address account, bool newIsFrozen) external;
    function settle(
        Market calldata market,
        uint256 collateralIndex,
        address borrower,
        uint256 seizedAssets,
        uint256 maxRepaid
    ) external returns (uint256, uint256);

    /// BORROWER FUNCTIONS ///
    function mint(address borrower, uint256 assets) external;

    /// VIEW FUNCTIONS ///
    function canTransfer(address token, address to) external view returns (bool);
}
