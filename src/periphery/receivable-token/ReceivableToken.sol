// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {IMidnight, Market} from "../../interfaces/IMidnight.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IReceivableTokenFactory, ReceivableTokenDeployment} from "./interfaces/IReceivableTokenFactory.sol";
import {
    IReceivableToken,
    Signature,
    SET_MINT_ALLOWANCE_TYPEHASH,
    EIP712_DOMAIN_TYPEHASH
} from "./interfaces/IReceivableToken.sol";

/// @dev Claims on the receipts paid to this contract, meant to be used as collateral on Midnight.
///
/// RECEIPTS
/// @dev Receipts are paid in the asset directly to this contract, by plain transfers. Each token is redeemable for one
/// unit of the asset as long as the contract holds it.
///
/// REPORT
/// @dev The signer can set an account's mint allowance once, directly or by signing the nonce, account and amount.
/// Excess receipts can only be extracted by minting within the remaining allowances and redeeming.
///
/// REDEMPTIONS
/// @dev Tokens redeem one for one, first come, first served: if the receipts fall short, the last holders to redeem
/// bear the shortfall.
///
/// HOLDERS
/// @dev Whitelisted accounts are Midnight, this contract, accounts the whitelister adds via `whitelist`, and
/// accounts that successfully call `mint`. Whitelisting is permanent.
/// @dev Only whitelisted accounts can receive tokens. Zero-value transfers to any account succeed, so a liquidation
/// that only realizes bad debt works with any receiver.
/// @dev Midnight, set by the factory, is always whitelisted, so nothing can freeze the tokens supplied as
/// collateral on Midnight.
///
/// LIQUIDATIONS
/// @dev Liquidators need no token whitelisting through this contract's liquidate callback; the market's liquidator
/// gate still applies. A liquidator calls Midnight's
/// liquidate with this contract as `receiver` and `callback`. Midnight transfers the seized tokens here, then calls
/// onLiquidate, which burns them, approves Midnight for the repaid units and sends the rest of the seized amount, in
/// assets, to the liquidator, who never holds the token.
/// @dev With an oracle valuing the token at one unit of the asset, the repaid units never exceed the seized tokens,
/// since the liquidation incentive is at least 1, so the liquidator needs no capital. The liquidation reverts if the
/// repaid units exceed the seized tokens, which can happen once the oracle values the token above one unit of the
/// asset, or if the contract does not hold enough cash.
/// @dev The callback only works on markets whose loan token is the asset. On other markets, only whitelisted
/// accounts can receive seized tokens.
///
/// USAGE
/// @dev Accounts with an allowance mint tokens and can sell them, or supply them as collateral on any Midnight market
/// that lists them and sell debt against them. Borrowers can repay directly with loan tokens or through this
/// contract's repay callback once the receipts are in. Liquidators can liquidate undercollateralized positions,
/// or positions with debt after maturity, subject to Midnight's liquidation lock and the market's liquidator gate.
/// @dev The borrower first authorizes this contract on Midnight, then calls repay with this contract as `callback`
/// and the ABI-encoded collateral index as data. onRepay withdraws and burns the borrower's tokens and approves
/// Midnight for the repaid units. No explicit whitelisting is needed. The callback only works on markets whose loan
/// token is the asset and reverts if the contract does not hold enough cash.
/// @dev A partial repayment reverts if withdrawing the redeemed collateral leaves the position unhealthy.
///
/// TRUST
/// @dev Holders trust `signer` to attest to the report, `whitelister` to whitelist other holders, and the payers to pay
/// the receivables. The factory verifies the signer's authorization for the token's deployment parameters.
contract ReceivableToken is IReceivableToken {
    struct MintAllowance {
        uint256 remaining;
        bool isSet;
    }

    /// STORAGE ///
    address public immutable midnight;
    address public immutable asset;
    address public immutable whitelister;
    address public immutable signer;
    address public immutable factory;
    uint256 public immutable nonce;
    uint8 public immutable decimals;

    string public name;
    string public symbol;
    mapping(address account => bool) internal _isWhitelisted;
    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    mapping(address account => MintAllowance) internal _mintAllowances;

    /// CONSTRUCTOR ///

    constructor() {
        factory = msg.sender;
        ReceivableTokenDeployment memory parameters = IReceivableTokenFactory(factory).deploymentParameters();
        midnight = IReceivableTokenFactory(factory).midnight();
        asset = parameters.asset;
        whitelister = parameters.whitelister;
        signer = parameters.signer;
        nonce = parameters.nonce;
        decimals = IERC20(asset).decimals();
        name = parameters.name;
        symbol = parameters.symbol;
        emit Constructor(midnight, asset, whitelister, signer, name, symbol, decimals);
    }

    /// MULTICALL ///

    function multicall(bytes[] calldata calls) external {
        for (uint256 i = 0; i < calls.length; i++) {
            (bool success, bytes memory returnData) = address(this).delegatecall(calls[i]);
            if (!success) {
                assembly ("memory-safe") {
                    revert(add(returnData, 0x20), mload(returnData))
                }
            }
        }
    }

    /// REPORT FUNCTIONS ///

    function setMintAllowance(address account, uint256 amount) external {
        require(msg.sender == signer, NotSigner());
        _setMintAllowance(_unsetMintAllowance(account), account, amount);
    }

    function setMintAllowanceWithSig(address account, uint256 amount, Signature calldata signature) external {
        MintAllowance storage mintAllowance = _unsetMintAllowance(account);

        bytes32 hashStruct = keccak256(abi.encode(SET_MINT_ALLOWANCE_TYPEHASH, nonce, account, amount));
        bytes32 domainSeparator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, factory));
        bytes32 digest = keccak256(bytes.concat("\x19\x01", domainSeparator, hashStruct));
        // forge-lint: disable-next-item(ecrecover) signature malleability cannot change the allowance or allow a second call.
        address recovered = ecrecover(digest, signature.v, signature.r, signature.s);
        require(recovered != address(0) && recovered == signer, InvalidSignature());

        _setMintAllowance(mintAllowance, account, amount);
    }

    function _unsetMintAllowance(address account) internal view returns (MintAllowance storage mintAllowance) {
        mintAllowance = _mintAllowances[account];
        require(!mintAllowance.isSet, MintAllowanceAlreadySet());
    }

    function _setMintAllowance(MintAllowance storage mintAllowance, address account, uint256 amount) internal {
        mintAllowance.remaining = amount;
        mintAllowance.isSet = true;
        emit SetMintAllowance(msg.sender, account, amount);
    }

    /// WHITELISTER FUNCTION ///

    /// @dev Whitelists `account` permanently. Emits `Whitelist` even if the account is already whitelisted.
    function whitelist(address account) external {
        require(msg.sender == whitelister, NotWhitelister());
        _isWhitelisted[account] = true;
        emit Whitelist(account);
    }

    /// MINTER FUNCTIONS ///

    /// @dev Mints `amount` tokens to the caller, within its allowance under the report, and whitelists the caller.
    function mint(uint256 amount) external {
        MintAllowance storage mintAllowance = _mintAllowances[msg.sender];
        require(mintAllowance.isSet && amount <= mintAllowance.remaining, ExceedsReceivables());
        mintAllowance.remaining -= amount;

        if (!_isWhitelisted[msg.sender]) {
            _isWhitelisted[msg.sender] = true;
            emit Whitelist(msg.sender);
        }
        emit Mint(msg.sender, amount);

        _credit(msg.sender, amount);
        emit Transfer(address(0), msg.sender, amount);
    }

    /// HOLDER FUNCTIONS ///

    /// @dev Burns `amount` tokens of the caller and sends `amount` assets to `receiver`.
    function redeem(uint256 amount, address receiver) external {
        require(amount <= cash(), InsufficientCash());
        _debit(msg.sender, amount);
        emit Transfer(msg.sender, address(0), amount);
        emit Redeem(msg.sender, receiver, amount);
        SafeTransferLib.safeTransfer(asset, receiver, amount);
    }

    /// LIQUIDATE CALLBACK ///

    /// @dev Called by Midnight in a liquidation with this contract as `receiver` and `callback`. Burns the seized
    /// tokens, approves Midnight for `repaidUnits` and sends the remaining assets to the liquidator (`caller`).
    function onLiquidate(
        address caller,
        bytes32 id,
        Market memory market,
        uint256 collateralIndex,
        uint256 seizedAssets,
        uint256 repaidUnits,
        address borrower,
        address receiver,
        bytes memory,
        uint256
    ) external returns (bytes32) {
        require(msg.sender == midnight, NotMidnight());
        require(receiver == address(this), InvalidLiquidation());
        require(market.collateralParams[collateralIndex].token == address(this), InvalidLiquidation());
        require(market.loanToken == asset, InvalidLiquidation());

        require(seizedAssets <= cash(), InsufficientCash());
        _debit(address(this), seizedAssets);
        emit Transfer(address(this), address(0), seizedAssets);
        emit RedeemSeized(caller, id, borrower, seizedAssets, repaidUnits);

        ERC20Lib.safeApprove(asset, midnight, repaidUnits);
        SafeTransferLib.safeTransfer(asset, caller, seizedAssets - repaidUnits);
        return CALLBACK_SUCCESS;
    }

    /// REPAY CALLBACK ///

    /// @dev Called by Midnight with this contract as `callback`. Withdraws and burns `units` tokens from
    /// `onBehalf`'s collateral and approves Midnight for the repaid units. Data is the ABI-encoded collateral index.
    function onRepay(bytes32 id, Market memory market, uint256 units, address onBehalf, bytes memory data)
        external
        returns (bytes32)
    {
        require(msg.sender == midnight, NotMidnight());
        uint256 collateralIndex = abi.decode(data, (uint256));
        require(market.collateralParams[collateralIndex].token == address(this), InvalidRepayment());
        require(market.loanToken == asset, InvalidRepayment());
        require(units <= cash(), InsufficientCash());

        IMidnight(midnight).withdrawCollateral(market, collateralIndex, units, onBehalf, address(this));
        _debit(address(this), units);
        emit Transfer(address(this), address(0), units);
        emit RedeemRepaid(id, onBehalf, units);

        ERC20Lib.safeApprove(asset, midnight, units);
        return CALLBACK_SUCCESS;
    }

    /// VIEW FUNCTIONS ///

    function remainingMintAllowance(address account) external view returns (uint256) {
        return _mintAllowances[account].remaining;
    }

    /// @dev Midnight and this contract are always whitelisted; other accounts are whitelisted via `whitelist` or `mint`.
    function isWhitelisted(address account) public view returns (bool) {
        return account == midnight || account == address(this) || _isWhitelisted[account];
    }

    /// @dev Receipts held by the contract.
    function cash() public view returns (uint256) {
        return IERC20(asset).balanceOf(address(this));
    }

    /// ERC20 ///

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            require(allowed >= amount, InsufficientAllowance());
            allowance[from][msg.sender] = allowed - amount;
            emit Approval(from, msg.sender, allowed - amount);
        } else {
            emit Approval(from, msg.sender, allowed);
        }
        _transfer(from, to, amount);
        return true;
    }

    /// HELPERS ///

    function _transfer(address from, address to, uint256 amount) internal {
        _debit(from, amount);
        _credit(to, amount);
        emit Transfer(from, to, amount);
    }

    /// @dev Only whitelisted accounts receive tokens; zero-value credits are no-ops for any account.
    function _credit(address to, uint256 amount) internal {
        require(amount == 0 || isWhitelisted(to), NotWhitelisted());
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function _debit(address from, uint256 amount) internal {
        uint256 balance = balanceOf[from];
        require(balance >= amount, InsufficientBalance());
        balanceOf[from] = balance - amount;
        totalSupply -= amount;
    }
}
