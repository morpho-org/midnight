// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {IMidnight, Market} from "../../interfaces/IMidnight.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {MerkleProofLib} from "./libraries/MerkleProofLib.sol";
import {IReceivableToken} from "./interfaces/IReceivableToken.sol";

/// @dev Claims on the receipts paid to this contract, meant to be used as collateral on Midnight.
///
/// RECEIPTS
/// @dev The whitelister approves the receipts and deposits them by calling `settle` once.
/// Direct transfers do not count toward settlement.
/// @dev Assets with reentrant transfer hooks are not supported.
///
/// REPORT
/// @dev The immutable `root` commits to a report of `(account, reported)` leaves, where `reported` is the cumulative
/// amount that `account` may mint before or after settlement. The signed `totalReported` is the sum of the allowances.
///
/// REDEMPTIONS
/// @dev Settlement fixes the rate at the assets deposited divided by `totalReported`, at most one asset unit per token.
/// Payouts round down. Direct redemption and both redemption callbacks revert before settlement.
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
/// onLiquidate, which burns them at the settlement rate. It approves Midnight for the repaid units and sends the
/// remaining assets to the liquidator, who never holds the token.
/// @dev The liquidation reverts if the redeemed assets do not cover the repaid units.
/// @dev The callback only works on markets whose loan token is the asset. On other markets, only whitelisted
/// accounts can receive seized tokens.
///
/// USAGE
/// @dev Accounts with an allowance mint tokens and can sell them, or supply them as collateral on any Midnight market
/// that lists them and sell debt against them. Borrowers can repay directly with loan tokens or through this
/// contract's repay callback after settlement. Liquidators can liquidate undercollateralized positions,
/// or positions with debt after maturity, subject to Midnight's liquidation lock and the market's liquidator gate.
/// @dev The borrower first authorizes this contract on Midnight, then calls repay with this contract as `callback`
/// and the ABI-encoded collateral index as data. onRepay withdraws and burns enough of the borrower's tokens at
/// the redemption rate, rounding up, and approves Midnight for the repaid units. No explicit whitelisting is needed.
/// The callback only works on markets whose loan token is the asset.
/// @dev A partial repayment reverts if withdrawing the redeemed collateral leaves the position unhealthy.
///
/// TRUST
/// @dev The report fixes who may mint and how much. Holders trust `signer` (verified by the factory over all
/// deployment parameters), `whitelister` to whitelist other holders and settle after receipts arrive, and the payers
/// to pay the receivables.
/// @dev `midnight` and `signer` are only guaranteed for tokens registered in `ReceivableTokenFactory.isReceivableToken`.
contract ReceivableToken is IReceivableToken {
    /// STORAGE ///
    address public immutable midnight;
    address public immutable asset;
    address public immutable whitelister;
    address public immutable signer;
    uint8 public immutable decimals;
    bytes32 public immutable root;
    uint256 public immutable totalReported;

    string public name;
    string public symbol;
    mapping(address account => bool) internal _isWhitelisted;
    uint256 public totalSupply;
    uint256 public totalMinted;
    uint256 public settledAssets;
    bool public settled;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    /// @dev Total tokens minted by the account.
    mapping(address account => uint256) public minted;

    /// CONSTRUCTOR ///

    constructor(
        address _midnight,
        address _asset,
        address _whitelister,
        address _signer,
        string memory _name,
        string memory _symbol,
        bytes32 _root,
        uint256 _totalReported
    ) {
        midnight = _midnight;
        asset = _asset;
        whitelister = _whitelister;
        signer = _signer;
        decimals = IERC20(_asset).decimals();
        root = _root;
        totalReported = _totalReported;
        name = _name;
        symbol = _symbol;
        emit Constructor(_midnight, _asset, _whitelister, _signer, _name, _symbol, decimals, _root, _totalReported);
    }

    /// WHITELISTER FUNCTIONS ///

    /// @dev Whitelists `account` permanently. Emits `Whitelist` even if the account is already whitelisted.
    function whitelist(address account) external {
        require(msg.sender == whitelister, NotWhitelister());
        _isWhitelisted[account] = true;
        emit Whitelist(account);
    }

    /// @dev Pulls `assets` from the whitelister and fixes the redemption rate.
    function settle(uint256 assets) external {
        require(msg.sender == whitelister, NotWhitelister());
        require(!settled, AlreadySettled());
        require(assets <= totalReported, ExceedsReceivables());
        settledAssets = assets;
        settled = true;
        emit Settle(msg.sender, assets);
        SafeTransferLib.safeTransferFrom(asset, msg.sender, address(this), assets);
    }

    /// MINTER FUNCTIONS ///

    /// @dev Mints `amount` tokens to the caller, within its allowance under the report, and whitelists the caller.
    /// @dev `reported` and `proof` must match `root` for the leaf (caller, reported).
    function mint(uint256 amount, uint256 reported, bytes32[] memory proof) external {
        bytes32 leaf = MerkleProofLib.leaf(msg.sender, reported);
        require(MerkleProofLib.verify(proof, root, leaf), InvalidProof());
        uint256 newMinted = minted[msg.sender] + amount;
        require(newMinted <= reported, ExceedsReceivables());
        require(amount <= totalReported - totalMinted, ExceedsReceivables());
        totalMinted += amount;
        minted[msg.sender] = newMinted;

        if (!_isWhitelisted[msg.sender]) {
            _isWhitelisted[msg.sender] = true;
            emit Whitelist(msg.sender);
        }
        emit Mint(msg.sender, amount, reported);

        _credit(msg.sender, amount);
        emit Transfer(address(0), msg.sender, amount);
    }

    /// HOLDER FUNCTIONS ///

    /// @dev Burns `amount` tokens of the caller and sends their pro-rata assets to `receiver`.
    function redeem(uint256 amount, address receiver) external {
        uint256 assets = _toAssets(amount);
        _burn(msg.sender, amount);
        emit Redeem(msg.sender, receiver, amount, assets);
        SafeTransferLib.safeTransfer(asset, receiver, assets);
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

        uint256 assets = _toAssets(seizedAssets);
        require(repaidUnits <= assets, InvalidLiquidation());
        _burn(address(this), seizedAssets);
        emit RedeemSeized(caller, id, borrower, seizedAssets, repaidUnits, assets);

        ERC20Lib.safeApprove(asset, midnight, repaidUnits);
        SafeTransferLib.safeTransfer(asset, caller, assets - repaidUnits);
        return CALLBACK_SUCCESS;
    }

    /// REPAY CALLBACK ///

    /// @dev Called by Midnight with this contract as `callback`. Withdraws and burns enough tokens from
    /// `onBehalf`'s collateral to cover `units`. Data is the ABI-encoded collateral index.
    function onRepay(bytes32 id, Market memory market, uint256 units, address onBehalf, bytes memory data)
        external
        returns (bytes32)
    {
        require(msg.sender == midnight, NotMidnight());
        uint256 collateralIndex = abi.decode(data, (uint256));
        require(market.collateralParams[collateralIndex].token == address(this), InvalidRepayment());
        require(market.loanToken == asset, InvalidRepayment());
        uint256 tokens = _toTokens(units);

        IMidnight(midnight).withdrawCollateral(market, collateralIndex, tokens, onBehalf, address(this));
        _burn(address(this), tokens);
        emit RedeemRepaid(id, onBehalf, units, tokens);

        ERC20Lib.safeApprove(asset, midnight, units);
        return CALLBACK_SUCCESS;
    }

    /// VIEW FUNCTIONS ///

    /// @dev Midnight and this contract are always whitelisted; other accounts are whitelisted via `whitelist` or `mint`.
    function isWhitelisted(address account) public view returns (bool) {
        return account == midnight || account == address(this) || _isWhitelisted[account];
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

    function _toAssets(uint256 tokens) internal view returns (uint256) {
        require(settled, NotSettled());
        return settledAssets < totalReported ? UtilsLib.mulDivDown(tokens, settledAssets, totalReported) : tokens;
    }

    function _toTokens(uint256 assets) internal view returns (uint256) {
        require(settled, NotSettled());
        require(assets <= settledAssets, InsufficientCash());
        return
            assets != 0 && settledAssets < totalReported
                ? UtilsLib.mulDivUp(assets, totalReported, settledAssets)
                : assets;
    }

    function _burn(address from, uint256 amount) internal {
        _debit(from, amount);
        emit Transfer(from, address(0), amount);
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
