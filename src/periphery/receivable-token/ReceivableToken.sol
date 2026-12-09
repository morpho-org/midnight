// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {IMidnight, Market} from "../../interfaces/IMidnight.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IReceivableIssuer} from "./interfaces/IReceivableIssuer.sol";
import {IReceivableToken} from "./interfaces/IReceivableToken.sol";

/// @dev Claims on a receivable that is paid to this contract in one settlement, meant to be used as collateral on
/// Midnight.
///
/// ISSUANCE
/// @dev The issuer is the account that created the token through the factory. Until settlement, it sets how many
/// tokens each account can mint. An account can mint within its allowance before or after settlement.
///
/// SETTLEMENT
/// @dev The settler sends the assets paid for the receivable to this contract, then calls `settle` once with their
/// amount. The amount is only known at settlement: the receivable can pay less or more than one unit of the asset
/// per token.
/// @dev The settled assets are shared between the tokens minted and the mint allowances left at settlement, so an
/// account that did not mint before settlement is paid like the others.
///
/// REDEMPTIONS
/// @dev Once settled, every token redeems for the same share of the settled assets, rounded down. Nothing redeems
/// before settlement. An account can use `mintAndRedeem` to collect the share of the allowance it did not mint.
///
/// HOLDERS
/// @dev Midnight and this contract are always whitelisted. The issuer, which must implement `IReceivableIssuer`,
/// whitelists the other accounts, including the ones it lets mint.
/// @dev Only whitelisted accounts can receive tokens. Zero-value transfers to any account succeed, so a liquidation
/// that only realizes bad debt works with any receiver.
/// @dev Midnight, set by the factory, is always whitelisted, so nothing can freeze the tokens supplied as
/// collateral on Midnight.
///
/// LIQUIDATIONS
/// @dev Liquidators need no token whitelisting through this contract's liquidate callback; the market's liquidator
/// gate still applies. A liquidator calls Midnight's
/// liquidate with this contract as `receiver` and `callback`. Midnight transfers the seized tokens here, then calls
/// onLiquidate, which redeems them, approves Midnight for the repaid units and sends the rest of the redeemed assets
/// to the liquidator, who never holds the token.
/// @dev With an oracle valuing the token at most at what it redeems for, the repaid units never exceed the redeemed
/// assets, since the liquidation incentive is at least 1, so the liquidator needs no capital. The liquidation
/// reverts if the repaid units exceed the redeemed assets, which can happen once the oracle values the token above
/// what it redeems for, or if the token is not settled.
/// @dev The callback only works on markets whose loan token is the asset. On other markets, only whitelisted
/// accounts can receive seized tokens.
///
/// USAGE
/// @dev An account with a mint allowance mints tokens and can sell them, or supply them as collateral on any
/// Midnight market that lists them and sell debt against them. The market's LLTV should cover how far the
/// settlement can fall below the oracle price. Borrowers can repay directly with loan tokens or through this
/// contract's repay callback once the token is settled. Liquidators can liquidate undercollateralized positions,
/// or positions with debt after maturity, subject to Midnight's liquidation lock and the market's liquidator gate.
/// @dev The borrower first authorizes this contract on Midnight, then calls repay with this contract as `callback`
/// and the ABI-encoded collateral index as data. onRepay withdraws and redeems just enough of the borrower's tokens,
/// rounded up, and approves Midnight for the repaid units. No explicit whitelisting is needed. The callback only
/// works on markets whose loan token is the asset and reverts if the token is not settled or settled at zero.
/// @dev A partial repayment reverts if withdrawing the redeemed collateral leaves the position unhealthy.
///
/// TRUST
/// @dev Holders trust the issuer to set the mint allowances, which dilute the settlement, and to whitelist other
/// holders. They trust the settler to settle the assets owed. First check `isReceivableToken(token)` on the expected
/// factory, then verify that `issuer` and `settler` are the expected ones.
contract ReceivableToken is IReceivableToken {
    using UtilsLib for uint256;

    /// STORAGE ///
    address public immutable midnight;
    address public immutable issuer;
    address public immutable settler;
    address public immutable asset;
    uint8 public immutable decimals;

    string public name;
    string public symbol;
    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    mapping(address account => uint256) public mintAllowance;
    uint256 public totalMintAllowance;
    /// @dev Assets paid at settlement.
    uint256 public settlementAssets;
    /// @dev Tokens minted plus mint allowances at settlement. Zero until settled.
    uint256 public settlementSupply;

    /// CONSTRUCTOR ///

    constructor(
        address _midnight,
        address _issuer,
        address _settler,
        address _asset,
        string memory _name,
        string memory _symbol
    ) {
        midnight = _midnight;
        issuer = _issuer;
        settler = _settler;
        asset = _asset;
        decimals = IERC20(_asset).decimals();
        name = _name;
        symbol = _symbol;
        emit Constructor(_midnight, _issuer, _settler, _asset, decimals, _name, _symbol);
    }

    /// ISSUER FUNCTIONS ///

    /// @dev Sets how many more tokens `account` can mint. The issuer should whitelist the accounts it lets mint.
    function setMintAllowance(address account, uint256 newMintAllowance) external {
        require(msg.sender == issuer, NotIssuer());
        require(settlementSupply == 0, AlreadySettled());
        totalMintAllowance = totalMintAllowance - mintAllowance[account] + newMintAllowance;
        mintAllowance[account] = newMintAllowance;
        emit SetMintAllowance(account, newMintAllowance);
    }

    /// SETTLER FUNCTIONS ///

    /// @dev Fixes what the tokens redeem for. The settler must have sent `assets` to this contract beforehand.
    function settle(uint256 assets) external {
        require(msg.sender == settler, NotSettler());
        require(settlementSupply == 0, AlreadySettled());
        uint256 supply = totalSupply + totalMintAllowance;
        require(supply != 0, NoSupply());
        require(assets <= cash(), InsufficientCash());
        settlementAssets = assets;
        settlementSupply = supply;
        emit Settle(assets, supply);
    }

    /// MINTER FUNCTIONS ///

    /// @dev Mints `amount` tokens to `receiver`, within the caller's mint allowance.
    function mint(uint256 amount, address receiver) external {
        _mint(amount, receiver);
    }

    /// @dev Redeems `amount` tokens of the caller's mint allowance for assets sent to `receiver`.
    function mintAndRedeem(uint256 amount, address receiver) external returns (uint256) {
        _mint(amount, address(this));
        return _redeem(address(this), amount, receiver);
    }

    /// HOLDER FUNCTIONS ///

    /// @dev Burns `amount` tokens of the caller and sends the assets they redeem for to `receiver`.
    function redeem(uint256 amount, address receiver) external returns (uint256) {
        return _redeem(msg.sender, amount, receiver);
    }

    /// LIQUIDATE CALLBACK ///

    /// @dev Called by Midnight in a liquidation with this contract as `receiver` and `callback`. Redeems the seized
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

        uint256 assets = previewRedeem(seizedAssets);
        _debit(address(this), seizedAssets);
        emit Transfer(address(this), address(0), seizedAssets);
        emit RedeemSeized(caller, id, borrower, seizedAssets, assets, repaidUnits);

        ERC20Lib.safeApprove(asset, midnight, repaidUnits);
        SafeTransferLib.safeTransfer(asset, caller, assets - repaidUnits);
        return CALLBACK_SUCCESS;
    }

    /// REPAY CALLBACK ///

    /// @dev Called by Midnight with this contract as `callback`. Withdraws from `onBehalf`'s collateral the tokens
    /// that redeem for `units` assets, rounded up, burns them and approves Midnight for the repaid units. Data is the
    /// ABI-encoded collateral index.
    function onRepay(bytes32 id, Market memory market, uint256 units, address onBehalf, bytes memory data)
        external
        returns (bytes32)
    {
        require(msg.sender == midnight, NotMidnight());
        uint256 collateralIndex = abi.decode(data, (uint256));
        require(market.collateralParams[collateralIndex].token == address(this), InvalidRepayment());
        require(market.loanToken == asset, InvalidRepayment());
        require(settlementSupply != 0, NotSettled());

        uint256 amount = units.mulDivUp(settlementSupply, settlementAssets);
        IMidnight(midnight).withdrawCollateral(market, collateralIndex, amount, onBehalf, address(this));
        _debit(address(this), amount);
        emit Transfer(address(this), address(0), amount);
        emit RedeemRepaid(id, onBehalf, amount, units);

        ERC20Lib.safeApprove(asset, midnight, units);
        return CALLBACK_SUCCESS;
    }

    /// VIEW FUNCTIONS ///

    function isWhitelisted(address account) public view returns (bool) {
        return account == midnight || account == address(this) || IReceivableIssuer(issuer).isWhitelisted(account);
    }

    /// @dev Assets held by the contract.
    function cash() public view returns (uint256) {
        return IERC20(asset).balanceOf(address(this));
    }

    /// @dev Assets that `amount` tokens redeem for, rounded down.
    function previewRedeem(uint256 amount) public view returns (uint256) {
        require(settlementSupply != 0, NotSettled());
        return amount.mulDivDown(settlementAssets, settlementSupply);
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

    function _mint(uint256 amount, address receiver) internal {
        uint256 allowed = mintAllowance[msg.sender];
        require(amount <= allowed, InsufficientMintAllowance());
        mintAllowance[msg.sender] = allowed - amount;
        totalMintAllowance -= amount;
        emit Mint(msg.sender, receiver, amount);

        _credit(receiver, amount);
        emit Transfer(address(0), receiver, amount);
    }

    function _redeem(address from, uint256 amount, address receiver) internal returns (uint256 assets) {
        assets = previewRedeem(amount);
        _debit(from, amount);
        emit Transfer(from, address(0), amount);
        emit Redeem(msg.sender, receiver, amount, assets);
        SafeTransferLib.safeTransfer(asset, receiver, assets);
    }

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
