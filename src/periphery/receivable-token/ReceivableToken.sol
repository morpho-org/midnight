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
/// @dev The payer sends receipts to the beneficiary's queue, which funds tokens in settlement nonce order. Each token is
/// redeemable for one unit of the asset as long as this contract holds it.
///
/// REPORT
/// @dev The queue verifies the signed report and fixes this token's borrow power after deducting any
/// carried deficit. The queue's current beneficiary or its operators can mint to the beneficiary, up to that borrow
/// power. They can mint and redeem to collect the portion not used as collateral.
///
/// REDEMPTIONS
/// @dev Tokens redeem one for one, first come, first served: if the receipts fall short, the last holders to redeem
/// bear the shortfall.
///
/// HOLDERS
/// @dev Midnight and this contract are always whitelisted. The queue's whitelist applies to all its tokens.
/// Minting also whitelists the beneficiary on this token. Whitelisting is permanent.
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
/// @dev The beneficiary mints tokens and can sell them, or supply them as collateral on any Midnight market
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
/// @dev Holders trust the queue's owner to designate the beneficiary and whitelist other holders, the signer to report
/// settlements, and the payer to pay settlements. First check
/// `isReceivableToken(token)` on the expected factory, then verify that `IReceivableQueue(token.queue()).signer()`
/// is the expected signer.
/// @dev Operators can redeem the authorizing account's tokens to any receiver. The current beneficiary's operators
/// can also mint and redeem to any receiver. After a beneficiary change, they can only mint if authorized by the new
/// beneficiary; existing redemption permissions for the former beneficiary's own tokens are unchanged.
contract ReceivableToken is IReceivableToken {
    /// STORAGE ///
    address public immutable queue;
    address public immutable midnight;
    address public immutable asset;
    uint8 public immutable decimals;

    uint256 public borrowPower;
    uint256 public nonce;
    string public name;
    string public symbol;
    mapping(address account => bool) internal _mintWhitelisted;
    uint256 public totalSupply;
    mapping(address account => uint256) public balanceOf;
    mapping(address owner => mapping(address spender => uint256)) public allowance;
    /// @dev Total tokens ever minted, including before any beneficiary change.
    uint256 public minted;

    /// CONSTRUCTOR ///

    constructor() {
        queue = msg.sender;
        IReceivableQueue deployer = IReceivableQueue(queue);
        midnight = deployer.midnight();
        asset = deployer.asset();
        decimals = IERC20(asset).decimals();
        emit Constructor(queue, midnight, asset, decimals);
    }

    /// @dev The queue calls this once, immediately after deploying the token for its settlement nonce.
    function initialize(uint256 _borrowPower, uint256 _nonce) external {
        require(msg.sender == queue, NotQueue());
        borrowPower = _borrowPower;
        nonce = _nonce;
        IReceivableQueue deployer = IReceivableQueue(queue);
        string memory suffix = string.concat(" #", _toString(_nonce));
        name = string.concat(deployer.name(), suffix);
        symbol = string.concat(deployer.symbol(), suffix);
        emit Initialize(_borrowPower, _nonce, name, symbol);
    }

    /// MINTER FUNCTIONS ///

    /// @dev Mints `amount` tokens to the current beneficiary, within the fixed borrow power, and whitelists it.
    function mint(uint256 amount) external {
        _mint(amount);
    }

    /// @dev Mints `amount` tokens to the current beneficiary and redeems them for assets sent to `receiver`.
    function mintAndRedeem(uint256 amount, address receiver) external {
        address beneficiary = _mint(amount);
        _redeem(amount, beneficiary, receiver);
    }

    /// HOLDER FUNCTIONS ///

    /// @dev Burns `amount` tokens of `onBehalf` and sends `amount` assets to `receiver`.
    function redeem(uint256 amount, address onBehalf, address receiver) external {
        require(msg.sender == onBehalf || IReceivableQueue(queue).isAuthorized(onBehalf, msg.sender), Unauthorized());
        _redeem(amount, onBehalf, receiver);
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

    function isWhitelisted(address account) public view returns (bool) {
        return account == midnight || account == address(this) || _mintWhitelisted[account]
            || IReceivableQueue(queue).isWhitelisted(account);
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

    function _mint(uint256 amount) internal returns (address beneficiary) {
        IReceivableQueue receivableQueue = IReceivableQueue(queue);
        beneficiary = receivableQueue.beneficiary();
        require(msg.sender == beneficiary || receivableQueue.isAuthorized(beneficiary, msg.sender), NotBeneficiary());
        require(amount <= borrowPower - minted, ExceedsReceivables());
        minted += amount;

        if (!_mintWhitelisted[beneficiary] && !receivableQueue.isWhitelisted(beneficiary)) {
            _mintWhitelisted[beneficiary] = true;
            emit Whitelist(beneficiary, msg.sender);
        }
        emit Mint(msg.sender, beneficiary, amount);

        _credit(beneficiary, amount);
        emit Transfer(address(0), beneficiary, amount);
    }

    function _redeem(uint256 amount, address onBehalf, address receiver) internal {
        require(amount <= cash(), InsufficientCash());
        _debit(onBehalf, amount);
        emit Transfer(onBehalf, address(0), amount);
        emit Redeem(msg.sender, onBehalf, receiver, amount);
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
