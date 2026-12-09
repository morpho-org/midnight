// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {IERC20} from "./IERC20.sol";
import {ILiquidateCallback, IRepayCallback} from "../../../interfaces/ICallbacks.sol";

interface IReceivableToken is IERC20, ILiquidateCallback, IRepayCallback {
    /// ERRORS ///
    error AlreadySettled();
    error InsufficientAllowance();
    error InsufficientBalance();
    error InsufficientCash();
    error InsufficientMintAllowance();
    error InvalidLiquidation();
    error InvalidRepayment();
    error NoSupply();
    error NotIssuer();
    error NotMidnight();
    error NotSettled();
    error NotSettler();
    error NotWhitelisted();

    // forgefmt: disable-start
    /// EVENTS ///
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Constructor(address indexed midnight, address indexed issuer, address indexed settler, address asset, uint8 decimals, string name, string symbol);
    event SetMintAllowance(address indexed account, uint256 newMintAllowance);
    event Settle(uint256 assets, uint256 supply);
    event Mint(address indexed caller, address indexed receiver, uint256 amount);
    event Redeem(address indexed caller, address indexed receiver, uint256 amount, uint256 assets);
    event RedeemSeized(address indexed caller, bytes32 indexed id, address indexed borrower, uint256 amount, uint256 assets, uint256 repaidUnits);
    event RedeemRepaid(bytes32 indexed id, address indexed onBehalf, uint256 amount, uint256 units);

    /// STORAGE GETTERS ///
    function midnight() external view returns (address);
    function issuer() external view returns (address);
    function settler() external view returns (address);
    function asset() external view returns (address);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function allowance(address owner, address spender) external view returns (uint256);
    function mintAllowance(address account) external view returns (uint256);
    function totalMintAllowance() external view returns (uint256);
    function settlementAssets() external view returns (uint256);
    function settlementSupply() external view returns (uint256);

    /// VIEW FUNCTIONS ///
    function totalSupply() external view returns (uint256);
    function isWhitelisted(address account) external view returns (bool);
    function cash() external view returns (uint256);
    function previewRedeem(uint256 amount) external view returns (uint256);

    /// FUNCTIONS ///
    function setMintAllowance(address account, uint256 newMintAllowance) external;
    function settle(uint256 assets) external;
    function mint(uint256 amount, address receiver) external;
    function mintAndRedeem(uint256 amount, address receiver) external returns (uint256 assets);
    function redeem(uint256 amount, address receiver) external returns (uint256 assets);
    // forgefmt: disable-end
}
