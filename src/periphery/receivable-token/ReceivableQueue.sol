// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {IReceivableQueue, Signature, REPORT_TYPEHASH, EIP712_DOMAIN_TYPEHASH} from "./interfaces/IReceivableQueue.sol";
import {IReceivableToken} from "./interfaces/IReceivableToken.sol";
import {IReceivableTokenFactory} from "./interfaces/IReceivableTokenFactory.sol";

/// @dev Issuer and settler of receivable tokens for a payer that reports signed net settlements and pays them in
/// full to this contract.
/// @dev Applies signed reports in nonce order, creating one token per report with a positive net amount, and settles
/// the tokens oldest first, each for one unit of the asset per token.
/// @dev The queue holds the mint allowance of its tokens: only its current beneficiary can mint, through the queue.
/// @dev If block.chainid changes (hard fork), the EIP-712 domain separator changes and previously signed reports are no longer valid.
contract ReceivableQueue is IReceivableQueue {
    address public immutable tokenFactory;
    address public immutable asset;
    address public immutable signer;
    address public owner;
    address public beneficiary;
    string public name;
    string public symbol;
    mapping(address account => bool) public isWhitelisted;

    uint256 public nextNonce;
    uint256 public deficit;
    address[] internal tokens;
    uint256 public head;
    mapping(address token => uint256) public borrowPower;

    constructor(
        address _tokenFactory,
        address _owner,
        address _beneficiary,
        address _asset,
        address _signer,
        string memory _name,
        string memory _symbol
    ) {
        tokenFactory = _tokenFactory;
        owner = _owner;
        beneficiary = _beneficiary;
        asset = _asset;
        signer = _signer;
        name = _name;
        symbol = _symbol;
    }

    /// OWNER FUNCTIONS ///

    function setOwner(address newOwner) external {
        require(msg.sender == owner, NotOwner());
        owner = newOwner;
        emit SetOwner(newOwner, msg.sender);
    }

    /// @dev Changes who can mint the remaining borrow power of this queue's tokens.
    function setBeneficiary(address newBeneficiary) external {
        require(msg.sender == owner, NotOwner());
        beneficiary = newBeneficiary;
        emit SetBeneficiary(newBeneficiary, msg.sender);
    }

    /// @dev Permanently whitelists `account` on every token from this queue. Emits `Whitelist` on repeat calls.
    function whitelist(address account) external {
        require(msg.sender == owner, NotOwner());
        isWhitelisted[account] = true;
        emit Whitelist(account, msg.sender);
    }

    /// BENEFICIARY FUNCTIONS ///

    /// @dev Mints `amount` of `token` to the beneficiary, within the token's remaining borrow power, and
    /// permanently whitelists the beneficiary on every token from this queue.
    function mint(address token, uint256 amount) external {
        require(msg.sender == beneficiary, NotBeneficiary());
        require(borrowPower[token] != 0, NotToken());
        if (!isWhitelisted[msg.sender]) {
            isWhitelisted[msg.sender] = true;
            emit Whitelist(msg.sender, msg.sender);
        }
        IReceivableToken(token).mint(amount, msg.sender);
    }

    /// @dev Redeems `amount` of `token`'s remaining borrow power for assets sent to `receiver`, once `token` is
    /// settled.
    function mintAndRedeem(address token, uint256 amount, address receiver) external {
        require(msg.sender == beneficiary, NotBeneficiary());
        require(borrowPower[token] != 0, NotToken());
        IReceivableToken(token).mintAndRedeem(amount, receiver);
    }

    /// PERMISSIONLESS FUNCTIONS ///

    /// @dev Anyone can relay a signed report. Negative amounts reduce the borrow power of future tokens, not
    /// existing ones.
    function submitReport(uint256 nonce, int256 amount, Signature calldata signature) external returns (address token) {
        require(nonce == nextNonce++, InvalidNonce());

        bytes32 hashStruct = keccak256(abi.encode(REPORT_TYPEHASH, nonce, amount));
        bytes32 domainSeparator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, address(this)));
        bytes32 digest = keccak256(bytes.concat("\x19\x01", domainSeparator, hashStruct));
        // forge-lint: disable-next-item(ecrecover) malleability is ok thanks to the nonce.
        address recovered = ecrecover(digest, signature.v, signature.r, signature.s);
        require(recovered != address(0) && recovered == signer, InvalidSignature());

        uint256 capacity;
        if (amount < 0) {
            require(amount != type(int256).min, InvalidAmount());
            // forge-lint: disable-next-line(unsafe-typecast)
            deficit += uint256(-amount);
        } else if (amount > 0) {
            // forge-lint: disable-next-line(unsafe-typecast)
            uint256 positiveAmount = uint256(amount);
            uint256 absorbed = UtilsLib.min(positiveAmount, deficit);
            deficit -= absorbed;
            capacity = positiveAmount - absorbed;

            if (capacity != 0) {
                token = _createToken(nonce, capacity);
                tokens.push(token);
                borrowPower[token] = capacity;
            }
        }

        emit SubmitReport(nonce, amount, token, capacity, deficit, msg.sender);
    }

    /// @dev Settles tokens in full with the assets held by the queue, oldest first, and stops at the first token
    /// the queue cannot pay in full. Any credit left stays for future settlements.
    /// @dev The asset must debit the queue and credit the token by exactly the transferred amount without
    /// reentering distribution.
    function distribute(uint256 maxTokens) external returns (uint256 distributed) {
        if (maxTokens == 0 || head == tokens.length) return 0;

        uint256 balance = IERC20(asset).balanceOf(address(this));
        for (uint256 i; i < maxTokens && head < tokens.length; ++i) {
            address token = tokens[head];
            uint256 amount = borrowPower[token];
            if (amount > balance) break;
            balance -= amount;
            distributed += amount;
            ++head;
            emit Distribute(token, amount, msg.sender);

            SafeTransferLib.safeTransfer(asset, token, amount);
            IReceivableToken(token).settle(amount);
        }
    }

    /// VIEW FUNCTIONS ///

    function length() external view returns (uint256) {
        return tokens.length;
    }

    function tokenAt(uint256 index) external view returns (address) {
        return tokens[index];
    }

    /// HELPERS ///

    function _createToken(uint256 nonce, uint256 capacity) internal returns (address token) {
        string memory suffix = string.concat(" #", _toString(nonce));
        token = IReceivableTokenFactory(tokenFactory)
            .createToken(
                address(this), asset, string.concat(name, suffix), string.concat(symbol, suffix), bytes32(nonce)
            );
        IReceivableToken(token).setMintAllowance(address(this), capacity);
    }

    function _toString(uint256 value) internal pure returns (string memory) {
        uint256 digits = 1;
        for (uint256 remaining = value; remaining >= 10; remaining /= 10) {
            ++digits;
        }
        bytes memory result = new bytes(digits);
        while (digits != 0) {
            // forge-lint: disable-next-line(unsafe-typecast)
            result[--digits] = bytes1(uint8(48 + value % 10));
            value /= 10;
        }
        return string(result);
    }
}
