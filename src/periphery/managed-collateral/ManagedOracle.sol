// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {IOracle} from "../../interfaces/IOracle.sol";
import {IManagedOracle} from "./interfaces/IManagedOracle.sol";

/// @dev Returns the price of the base oracle, except during a settlement, where the manager sets the price.
/// @dev The settlement price is in transient storage, so it can't outlive the transaction of the settlement.
contract ManagedOracle is IManagedOracle {
    address public immutable MANAGER;
    address public immutable BASE_ORACLE;

    bool internal transient isSettling;
    uint256 internal transient settlementPrice;

    constructor(address _baseOracle) {
        MANAGER = msg.sender;
        BASE_ORACLE = _baseOracle;
    }

    function startSettlement(uint256 newSettlementPrice) external {
        require(msg.sender == MANAGER, OnlyManager());
        isSettling = true;
        settlementPrice = newSettlementPrice;
    }

    function endSettlement() external {
        require(msg.sender == MANAGER, OnlyManager());
        isSettling = false;
    }

    function price() external view returns (uint256) {
        return isSettling ? settlementPrice : IOracle(BASE_ORACLE).price();
    }
}
