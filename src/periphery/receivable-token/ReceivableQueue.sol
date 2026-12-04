// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {SafeTransferLib} from "../../libraries/SafeTransferLib.sol";
import {UtilsLib} from "../../libraries/UtilsLib.sol";
import {ReceivableToken} from "./ReceivableToken.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {
    IReceivableQueue,
    Signature,
    SETTLEMENT_TYPEHASH,
    EIP712_DOMAIN_TYPEHASH
} from "./interfaces/IReceivableQueue.sol";
import {IReceivableQueueFactory} from "./interfaces/IReceivableQueueFactory.sol";

/// @dev Applies an acquirer's signed settlements in nonce order and routes payments to the oldest unpaid token first.
/// @dev If block.chainid changes (hard fork), the EIP-712 domain separator changes and previously signed reports are no longer valid.
contract ReceivableQueue is IReceivableQueue {
    address public immutable factory;
    address public immutable midnight;
    address public immutable asset;
    address public immutable signer;
    address public owner;
    address public acquirer;
    address public whitelister;
    string public name;
    string public symbol;
    mapping(address account => bool) public isWhitelisted;

    uint256 public nextNonce;
    uint256 public deficit;
    address[] internal tokens;
    uint256 public head;
    mapping(address token => uint256) public borrowPower;
    mapping(address token => uint256) public paid;

    constructor(
        address _midnight,
        address _owner,
        address _acquirer,
        address _asset,
        address _signer,
        address _whitelister,
        string memory _name,
        string memory _symbol
    ) {
        factory = msg.sender;
        midnight = _midnight;
        owner = _owner;
        acquirer = _acquirer;
        asset = _asset;
        signer = _signer;
        whitelister = _whitelister;
        name = _name;
        symbol = _symbol;
    }

    function setOwner(address newOwner) external {
        require(msg.sender == owner, NotOwner());
        owner = newOwner;
        emit SetOwner(newOwner, msg.sender);
    }

    /// @dev Changes who can mint the remaining capacity of this queue's tokens.
    function setAcquirer(address newAcquirer) external {
        require(msg.sender == owner, NotOwner());
        acquirer = newAcquirer;
        emit SetAcquirer(newAcquirer, msg.sender);
    }

    /// @dev Changes who can add whitelist entries without affecting existing entries.
    function setWhitelister(address newWhitelister) external {
        require(msg.sender == owner, NotOwner());
        whitelister = newWhitelister;
        emit SetWhitelister(newWhitelister, msg.sender);
    }

    /// @dev Permanently whitelists `account` on every token from this queue. Emits `Whitelist` on repeat calls.
    function whitelist(address account) external {
        require(msg.sender == whitelister, NotWhitelister());
        isWhitelisted[account] = true;
        emit Whitelist(account, msg.sender);
    }

    /// @dev Anyone can relay a signed report. Negative amounts reduce the capacity of future tokens, not existing ones.
    function pushSettlement(uint256 nonce, int256 amount, Signature calldata signature)
        external
        returns (address token)
    {
        require(nonce == nextNonce++, InvalidNonce());

        bytes32 hashStruct = keccak256(abi.encode(SETTLEMENT_TYPEHASH, nonce, amount));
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

        emit PushSettlement(nonce, amount, token, capacity, deficit, msg.sender);
    }

    /// @dev Routes assets held by the queue. Any credit left after paying all tokens stays for future settlements.
    /// @dev The asset must debit the queue by exactly the transferred amount without reentering distribution.
    function distribute(uint256 maxTokens) external returns (uint256 distributed) {
        if (maxTokens == 0 || head == tokens.length) return 0;

        uint256 balance = IERC20(asset).balanceOf(address(this));
        for (uint256 i; i < maxTokens && balance != 0 && head < tokens.length; ++i) {
            address token = tokens[head];
            uint256 remaining = borrowPower[token] - paid[token];
            uint256 amount = UtilsLib.min(remaining, balance);
            balance -= amount;
            paid[token] += amount;
            distributed += amount;
            emit Distribute(token, amount, msg.sender);

            if (amount == remaining) {
                ++head;
                emit Pop(token, msg.sender);
            }

            SafeTransferLib.safeTransfer(asset, token, amount);
        }
    }

    function length() external view returns (uint256) {
        return tokens.length;
    }

    function tokenAt(uint256 index) external view returns (address) {
        return tokens[index];
    }

    function _createToken(uint256 nonce, uint256 capacity) internal returns (address token) {
        ReceivableToken created = new ReceivableToken{salt: bytes32(nonce)}();
        created.initialize(capacity, nonce);
        token = address(created);
        IReceivableQueueFactory(factory).registerToken(token);
    }
}
