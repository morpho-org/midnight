// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {IERC20} from "./IERC20.sol";
import {ILiquidateCallback, IRepayCallback} from "../../../interfaces/ICallbacks.sol";

struct Signature {
    uint8 v;
    bytes32 r;
    bytes32 s;
}

/// @dev keccak256("SetMintAllowance(uint256 nonce,address account,uint256 amount)").
bytes32 constant SET_MINT_ALLOWANCE_TYPEHASH = 0x2bd65087c3cc32f7bbc3f6e767fc3a6fa0c98b1c73e7d601727e0cae3ce8565b;

/// @dev keccak256("EIP712Domain(uint256 chainId,address verifyingContract)").
bytes32 constant EIP712_DOMAIN_TYPEHASH = 0x47e79534a245952e8b16893a336b85a3d9ea9fa8c573f3d803afb92a79469218;

interface IReceivableToken is IERC20, ILiquidateCallback, IRepayCallback {
    /// ERRORS ///
    error ExceedsReceivables();
    error InsufficientAllowance();
    error InsufficientBalance();
    error InsufficientCash();
    error InvalidLiquidation();
    error InvalidRepayment();
    error InvalidSignature();
    error MintAllowanceAlreadySet();
    error NotMidnight();
    error NotSigner();
    error NotWhitelisted();
    error NotWhitelister();

    // forgefmt: disable-start
    /// EVENTS ///
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Constructor(address indexed midnight, address indexed asset, address whitelister, address signer, string name, string symbol, uint8 decimals);
    event SetMintAllowance(address indexed caller, address indexed account, uint256 amount);
    event Whitelist(address indexed account);
    event Mint(address indexed account, uint256 amount);
    event Redeem(address indexed caller, address indexed receiver, uint256 amount);
    event RedeemSeized(address indexed caller, bytes32 indexed id, address indexed borrower, uint256 amount, uint256 repaidUnits);
    event RedeemRepaid(bytes32 indexed id, address indexed onBehalf, uint256 units);

    /// STORAGE GETTERS ///
    function midnight() external view returns (address);
    function asset() external view returns (address);
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function allowance(address owner, address spender) external view returns (uint256);
    function whitelister() external view returns (address);
    function signer() external view returns (address);
    function factory() external view returns (address);
    function nonce() external view returns (uint256);
    function isWhitelisted(address account) external view returns (bool);

    /// VIEW FUNCTIONS ///
    function totalSupply() external view returns (uint256);
    function cash() external view returns (uint256);
    function remainingMintAllowance(address account) external view returns (uint256);

    /// FUNCTIONS ///
    function multicall(bytes[] memory calls) external;
    function setMintAllowance(address account, uint256 amount) external;
    function setMintAllowanceWithSig(address account, uint256 amount, Signature memory signature) external;
    function whitelist(address account) external;
    function mint(uint256 amount) external;
    function redeem(uint256 amount, address receiver) external;
    // forgefmt: disable-end
}
