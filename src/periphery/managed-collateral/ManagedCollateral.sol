// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ICollateralManager} from "./interfaces/ICollateralManager.sol";
import {IManagedCollateral} from "./interfaces/IManagedCollateral.sol";

/// @dev Collateral token shared by all the borrowers of a manager.
/// @dev Only the manager can mint, and it can only burn its own tokens.
/// @dev The manager decides which transfers are allowed, see canTransfer in CollateralManager.
contract ManagedCollateral is IManagedCollateral {
    address public immutable MANAGER;
    uint8 public immutable decimals;

    string public name;
    string public symbol;
    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        MANAGER = msg.sender;
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    function mint(address to, uint256 value) external {
        require(msg.sender == MANAGER, OnlyManager());
        totalSupply += value;
        balanceOf[to] += value;
        emit Transfer(address(0), to, value);
    }

    function burn(uint256 value) external {
        require(msg.sender == MANAGER, OnlyManager());
        balanceOf[msg.sender] -= value;
        totalSupply -= value;
        emit Transfer(msg.sender, address(0), value);
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transfer(address to, uint256 value) external returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    /// @dev An allowance of type(uint256).max is not decreased.
    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        uint256 _allowance = allowance[from][msg.sender];
        if (_allowance < type(uint256).max) allowance[from][msg.sender] = _allowance - value;
        _transfer(from, to, value);
        return true;
    }

    function _transfer(address from, address to, uint256 value) internal {
        require(ICollateralManager(MANAGER).canTransfer(from, to), TransferNotAllowed());
        balanceOf[from] -= value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
    }
}
