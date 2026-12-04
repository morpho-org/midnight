// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {IMidnight, Market} from "../../interfaces/IMidnight.sol";
import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IReceivableQueue} from "./interfaces/IReceivableQueue.sol";
import {IReceivableToken} from "./interfaces/IReceivableToken.sol";

/// @dev Claims on the receipts paid to this contract, meant to be used as collateral on Midnight.
///
/// RECEIPTS
/// @dev The payer sends receipts to the acquirer's queue, which funds tokens in settlement nonce order. Each token is
/// redeemable for one unit of the asset as long as this contract holds it.
///
/// REPORT
/// @dev The queue verifies the signed settlement report and fixes this token's borrow power after deducting any
/// carried deficit. Only the acquirer can mint, up to that borrow power. The acquirer can mint and redeem to collect
/// the portion it did not use as collateral. The settlement date is informational.
///
/// REDEMPTIONS
/// @dev Tokens redeem one for one, first come, first served: if the receipts fall short, the last holders to redeem
/// bear the shortfall.
///
/// HOLDERS
/// @dev Whitelisted accounts are Midnight, this contract, accounts the whitelister adds via `whitelist`, and
/// the acquirer after a successful mint. Whitelisting is permanent.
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
/// @dev The acquirer mints tokens and can sell them, or supply them as collateral on any Midnight market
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
/// @dev Holders trust the signer to report settlements, the whitelister to whitelist other holders, and the payer
/// to pay the settlements. Verify `ReceivableQueueFactory.isReceivableToken(token)` on the expected factory and
/// that `IReceivableQueue(token.queue()).signer()` is the expected signer.
contract ReceivableToken is IReceivableToken {
    /// STORAGE ///
    address public immutable queue;
    address public immutable midnight;
    address public immutable asset;
    address public immutable acquirer;
    address public immutable whitelister;
    address public immutable signer;
    uint256 public immutable borrowPower;
    uint64 public immutable settlementDate;
    uint256 public immutable nonce;
    uint8 public immutable decimals;

    string public name;
    string public symbol;
    mapping(address account => bool) internal _isWhitelisted;
    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    /// @dev Total tokens minted by the acquirer.
    uint256 public minted;

    /// CONSTRUCTOR ///

    constructor() {
        queue = msg.sender;
        IReceivableQueue deployer = IReceivableQueue(queue);
        midnight = deployer.midnight();
        asset = deployer.asset();
        acquirer = deployer.acquirer();
        whitelister = deployer.whitelister();
        signer = deployer.signer();
        (borrowPower, settlementDate, nonce) = deployer.pendingToken();
        decimals = IERC20(asset).decimals();
        string memory suffix = string.concat(" #", _toString(nonce));
        name = string.concat(deployer.name(), suffix);
        symbol = string.concat(deployer.symbol(), suffix);
        emit Constructor(
            queue,
            midnight,
            asset,
            acquirer,
            whitelister,
            signer,
            name,
            symbol,
            decimals,
            borrowPower,
            settlementDate,
            nonce
        );
    }

    /// WHITELISTER FUNCTION ///

    /// @dev Whitelists `account` permanently. Emits `Whitelist` even if the account is already whitelisted.
    function whitelist(address account) external {
        require(msg.sender == whitelister, NotWhitelister());
        _isWhitelisted[account] = true;
        emit Whitelist(account, msg.sender);
    }

    /// MINTER FUNCTIONS ///

    /// @dev Mints `amount` tokens to the acquirer, within the fixed borrow power, and whitelists the acquirer.
    function mint(uint256 amount) external {
        _mint(amount);
    }

    /// @dev Mints `amount` tokens to the acquirer and redeems them for assets sent to `receiver`.
    function mintAndRedeem(uint256 amount, address receiver) external {
        _mint(amount);
        _redeem(amount, receiver);
    }

    /// HOLDER FUNCTIONS ///

    /// @dev Burns `amount` tokens of the caller and sends `amount` assets to `receiver`.
    function redeem(uint256 amount, address receiver) external {
        _redeem(amount, receiver);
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

    function _mint(uint256 amount) internal {
        require(msg.sender == acquirer, NotAcquirer());
        require(amount <= borrowPower - minted, ExceedsReceivables());
        minted += amount;

        if (!_isWhitelisted[msg.sender]) {
            _isWhitelisted[msg.sender] = true;
            emit Whitelist(msg.sender, msg.sender);
        }
        emit Mint(msg.sender, amount);

        _credit(msg.sender, amount);
        emit Transfer(address(0), msg.sender, amount);
    }

    function _redeem(uint256 amount, address receiver) internal {
        require(amount <= cash(), InsufficientCash());
        _debit(msg.sender, amount);
        emit Transfer(msg.sender, address(0), amount);
        emit Redeem(msg.sender, receiver, amount);
        SafeTransferLib.safeTransfer(asset, receiver, amount);
    }

    function _toString(uint256 value) internal pure returns (string memory) {
        uint256 digits = 1;
        for (uint256 remaining = value; remaining >= 10; remaining /= 10) ++digits;
        bytes memory result = new bytes(digits);
        while (digits != 0) {
            // forge-lint: disable-next-line(unsafe-typecast)
            result[--digits] = bytes1(uint8(48 + value % 10));
            value /= 10;
        }
        return string(result);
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
