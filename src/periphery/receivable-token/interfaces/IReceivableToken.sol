// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {IERC20} from "./IERC20.sol";
import {ILiquidateCallback, IRepayCallback} from "../../../interfaces/ICallbacks.sol";

interface IReceivableToken is IERC20, ILiquidateCallback, IRepayCallback {
    /// ERRORS ///
    error ExceedsReceivables();
    error InsufficientAllowance();
    error InsufficientBalance();
    error InsufficientCash();
    error InvalidLiquidation();
    error InvalidRepayment();
    error NotAcquirer();
    error NotMidnight();
    error NotWhitelisted();
    error NotWhitelister();

    // forgefmt: disable-start
    /// EVENTS ///
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Constructor(address indexed queue, address indexed midnight, address indexed asset, address acquirer, address whitelister, address signer, string name, string symbol, uint8 decimals, uint256 borrowPower, uint64 settlementDate, uint256 nonce);
    event Whitelist(address indexed account, address indexed caller);
    event Mint(address indexed account, uint256 amount);
    event Redeem(address indexed caller, address indexed receiver, uint256 amount);
    event RedeemSeized(address indexed caller, bytes32 indexed id, address indexed borrower, uint256 amount, uint256 repaidUnits);
    event RedeemRepaid(bytes32 indexed id, address indexed onBehalf, uint256 units);

    /// STORAGE GETTERS ///
    function queue() external view returns (address);
    function midnight() external view returns (address);
    function asset() external view returns (address);
    function acquirer() external view returns (address);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function allowance(address owner, address spender) external view returns (uint256);
    function whitelister() external view returns (address);
    function signer() external view returns (address);
    function isWhitelisted(address account) external view returns (bool);
    function borrowPower() external view returns (uint256);
    function settlementDate() external view returns (uint64);
    function nonce() external view returns (uint256);
    function minted() external view returns (uint256);

    /// VIEW FUNCTIONS ///
    function totalSupply() external view returns (uint256);
    function cash() external view returns (uint256);

    /// FUNCTIONS ///
    function whitelist(address account) external;
    function mint(uint256 amount) external;
    function mintAndRedeem(uint256 amount, address receiver) external;
    function redeem(uint256 amount, address receiver) external;
    // forgefmt: disable-end
}
