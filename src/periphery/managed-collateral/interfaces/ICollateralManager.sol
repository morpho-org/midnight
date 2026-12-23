// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {Market} from "../../../interfaces/IMidnight.sol";
import {IEnterGate, ILiquidatorGate} from "../../../interfaces/IGate.sol";

struct LockedPosition {
    bytes32 id;
    address borrower;
    uint256 collateral;
}

interface ICollateralManager is IEnterGate, ILiquidatorGate {
    /// ERRORS ///
    error AlreadyLocked();
    error InconsistentMarket();
    error NotLocked();
    error OnlyOperator();
    error OnlyOwner();

    /// EVENTS ///
    event Burn(uint256 assets);
    event Constructor(
        address indexed owner,
        address indexed operator,
        address midnight,
        address baseOracle,
        address token,
        address oracle
    );
    event Lock(bytes32 indexed id, address indexed borrower, uint256 collateral);
    event Mint(address indexed borrower, uint256 assets);
    event SetIsBorrower(address indexed account, bool newIsBorrower);
    event SetIsBundle(address indexed bundle, bool newIsBundle);
    event SetOperator(address indexed newOperator);
    event SetOwner(address indexed newOwner);
    event Settle(
        bytes32 indexed id,
        address indexed borrower,
        uint256 seizedAssets,
        uint256 maxRepaid,
        uint256 repaidUnits,
        uint256 badDebt
    );
    event Unlock(bytes32 indexed id, address indexed borrower);

    /// STORAGE GETTERS ///
    function MIDNIGHT() external view returns (address);
    function TOKEN() external view returns (address);
    function ORACLE() external view returns (address);
    function owner() external view returns (address);
    function operator() external view returns (address);
    function isBundle(address bundle) external view returns (bool);
    function isBorrower(address account) external view returns (bool);
    function lockedPositions(uint256 index) external view returns (bytes32, address, uint256);

    /// OWNER FUNCTIONS ///
    function setOwner(address newOwner) external;
    function setOperator(address newOperator) external;
    function setIsBundle(address bundle, bool newIsBundle) external;

    /// OPERATOR FUNCTIONS ///
    function setIsBorrower(address account, bool newIsBorrower) external;
    function mint(address borrower, uint256 assets) external;
    function burn(uint256 assets) external;
    function lock(bytes32 id, address borrower) external;
    function unlock(bytes32 id, address borrower) external;
    function settle(Market calldata market, address borrower, uint256 seizedAssets, uint256 maxRepaid)
        external
        returns (uint256, uint256);

    /// VIEW FUNCTIONS ///
    function canTransfer(address from, address to) external view returns (bool);
}
