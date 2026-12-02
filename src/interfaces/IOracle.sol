// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

interface IOracle {
    /// @dev Returns the value of one base unit of the collateral token in base units of the loan token,
    /// scaled by 1e36 (ORACLE_PRICE_SCALE).
    function price() external view returns (uint256);
}
