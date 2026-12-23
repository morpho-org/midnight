// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {IOracle} from "../../../interfaces/IOracle.sol";

interface IManagedOracle is IOracle {
    /// ERRORS ///
    error OnlyManager();

    /// STORAGE GETTERS ///
    function MANAGER() external view returns (address);
    function BASE_ORACLE() external view returns (address);

    /// FUNCTIONS ///
    function startSettlement(uint256 newSettlementPrice) external;
    function endSettlement() external;
}
