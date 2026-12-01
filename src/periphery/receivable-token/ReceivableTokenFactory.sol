// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ReceivableToken} from "./ReceivableToken.sol";
import {Signature, EIP712_DOMAIN_TYPEHASH} from "./interfaces/IReceivableToken.sol";
import {
    IReceivableTokenFactory,
    ReceivableTokenDeployment,
    CREATE_RECEIVABLE_TOKEN_TYPEHASH
} from "./interfaces/IReceivableTokenFactory.sol";

/// @dev Deploys `ReceivableToken`s from EIP-712 signed parameters with per-signer sequential nonces.
contract ReceivableTokenFactory is IReceivableTokenFactory {
    address public immutable midnight;
    bytes32 internal immutable _initCodeHash;

    mapping(address account => bool) public isReceivableToken;
    mapping(address signer => uint256) public nonces;
    ReceivableTokenDeployment internal _deploymentParameters;

    constructor(address _midnight) {
        midnight = _midnight;
        _initCodeHash = keccak256(type(ReceivableToken).creationCode);
        emit Constructor(_midnight);
    }

    function predictReceivableToken(address signer, uint256 nonce) external view returns (address) {
        bytes32 salt = keccak256(abi.encode(signer, nonce));
        return address(uint160(uint256(keccak256(abi.encodePacked(hex"ff", address(this), salt, _initCodeHash)))));
    }

    /// @dev Constructor parameters are only populated during deployment so the init code stays fixed.
    function deploymentParameters() external view returns (ReceivableTokenDeployment memory) {
        return _deploymentParameters;
    }

    function createReceivableToken(
        address signer,
        address whitelister,
        address asset,
        string memory name,
        string memory symbol,
        uint256 nonce,
        Signature calldata signature
    ) external returns (address) {
        require(signer != address(0), InvalidSigner());
        require(nonce == nonces[signer], InvalidNonce());

        bytes32 hashStruct = keccak256(
            abi.encode(
                CREATE_RECEIVABLE_TOKEN_TYPEHASH,
                whitelister,
                asset,
                keccak256(bytes(name)),
                keccak256(bytes(symbol)),
                nonce
            )
        );
        bytes32 domainSeparator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, address(this)));
        bytes32 digest = keccak256(bytes.concat("\x19\x01", domainSeparator, hashStruct));
        // forge-lint: disable-next-item(ecrecover) signature malleability cannot change the parameters or reuse a nonce.
        address recovered = ecrecover(digest, signature.v, signature.r, signature.s);
        require(recovered != address(0) && recovered == signer, InvalidSignature());

        nonces[signer] = nonce + 1;
        _deploymentParameters = ReceivableTokenDeployment({
            signer: signer, whitelister: whitelister, asset: asset, name: name, symbol: symbol, nonce: nonce
        });
        address newReceivableToken = address(new ReceivableToken{salt: keccak256(abi.encode(signer, nonce))}());
        delete _deploymentParameters;

        isReceivableToken[newReceivableToken] = true;
        emit CreateReceivableToken(signer, asset, newReceivableToken, whitelister, name, symbol, nonce, msg.sender);

        return newReceivableToken;
    }
}
