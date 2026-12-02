// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {IERC20} from "./IERC20.sol";
import {ILiquidateCallback, IRepayCallback} from "../../../interfaces/ICallbacks.sol";

interface IReceivableToken is IERC20, ILiquidateCallback, IRepayCallback {
    /// ERRORS ///
    error AlreadySettled();
    error ExceedsReceivables();
    error InsufficientAllowance();
    error InsufficientBalance();
    error InsufficientCash();
    error InvalidLiquidation();
    error InvalidProof();
    error InvalidRepayment();
    error NotMidnight();
    error NotSettled();
    error NotSettler();
    error NotWhitelisted();
    error NotWhitelister();

    // forgefmt: disable-start
    /// EVENTS ///
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Constructor(address indexed midnight, address indexed asset, address whitelister, address settler, address signer, string name, string symbol, uint8 decimals, bytes32 root, uint256 totalReported);
    event Whitelist(address indexed account);
    event Settle(address indexed caller, uint256 assets);
    event Mint(address indexed account, uint256 amount, uint256 reported);
    event Redeem(address indexed caller, address indexed receiver, uint256 tokens, uint256 assets);
    event RedeemSeized(address indexed caller, bytes32 indexed id, address indexed borrower, uint256 tokens, uint256 repaidUnits, uint256 assets);
    event RedeemRepaid(bytes32 indexed id, address indexed onBehalf, uint256 units, uint256 tokens);

    /// STORAGE GETTERS ///
    function midnight() external view returns (address);
    function asset() external view returns (address);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function allowance(address owner, address spender) external view returns (uint256);
    function whitelister() external view returns (address);
    function settler() external view returns (address);
    function signer() external view returns (address);
    function isWhitelisted(address account) external view returns (bool);
    function root() external view returns (bytes32);
    function totalReported() external view returns (uint256);
    function settledAssets() external view returns (uint256);
    function settled() external view returns (bool);
    function minted(address account) external view returns (uint256);

    /// VIEW FUNCTIONS ///
    function totalSupply() external view returns (uint256);

    /// FUNCTIONS ///
    function whitelist(address account) external;
    function settle(uint256 assets) external;
    function mint(uint256 amount, uint256 reported, bytes32[] memory proof) external;
    function redeem(uint256 amount, address receiver) external;
    // forgefmt: disable-end
}
