// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {ISlhDsaPriceRatifier, Ratification, EIP712_DOMAIN_TYPEHASH} from "./interfaces/ISlhDsaPriceRatifier.sol";
import {SET_IS_ROOT_RATIFIED_SUCCESS} from "./interfaces/IRatifiersV1Common.sol";
import {IMidnight, Offer} from "../interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS} from "../libraries/ConstantsLib.sol";
import {HashLib} from "./libraries/HashLib.sol";
import {SlhDsaHashLib} from "./libraries/SlhDsaHashLib.sol";
import {SlhDsaLib} from "./libraries/SlhDsaLib.sol";

/// @dev The post-quantum counterpart of PriceRatifierV1: setIsRootRatifiedWithSig takes an SLH-DSA signature instead of a secp256k1 one. Everything else behaves identically.
/// @dev This ratifier checks that an authorized address has ratified the root of a Merkle tree of offers, and that the offer is a leaf in that tree.
/// @dev The ratifier data must contain the root, the leaf index, the Merkle proof and the offer's allowed taker (or address(0)).
/// @dev The leaf index determines each sibling's left/right position during Merkle proof verification.
/// @dev A root can also be ratified with a signature.
/// @dev The nonce is per (maker, root) and shared by all the maker's authorized SLH-DSA public keys, instead of being per SLH-DSA public key, so that a ratification stays within a single storage slot.
/// @dev Hashing offers as in EIP-712, which allows clear signing of the tree in setIsRootRatifiedWithSig, credits to Seaport for this mechanism.
/// @dev The signed payload mirrors the PriceRatifierV1 one field for field, but under its own EIP-712 types: leaves are hashed as SlhDsaPriceRatifierOffer and the signed struct is SetIsRootRatified over a SlhDsaPriceRatifierOffer tree. A wallet clear-signing a ratification therefore names this ratifier's own type, instead of showing PriceRatifierV1Offer for a payload that PriceRatifierV1 could not consume anyway.
/// @dev An SLH-DSA public key is not an address, so Midnight's authorization cannot express it: makers authorize their own SLH-DSA public keys here instead, with setIsSlhDsaPublicKeyAuthorized. Authorizing an SLH-DSA public key is as powerful as authorizing a signer on Midnight, since it lets that key ratify any root of the maker.
/// @dev Signatures are checked by SlhDsaLib, third-party code vendored byte-identically from the implementation covered by nconsigny's Lean proof. It is a linked library whose verify is external, so the call is a DELEGATECALL: that implementation reads the signature from calldata and needs a call frame of its own.
/// @dev If block.chainid changes (hard fork), the EIP-712 domain separator changes and previously signed ratifications are no longer valid.
/// @dev This ratifier must only be used with the Midnight instance at MIDNIGHT.
/// @dev All offers in a tree are expected to share the same maker and ratifier. Otherwise all offers in a tree might not be ratified or unratified by a single call to either root setter.
contract SlhDsaPriceRatifier is ISlhDsaPriceRatifier {
    address public immutable MIDNIGHT;

    mapping(address maker => mapping(bytes32 root => Ratification)) public ratification;
    mapping(address maker => mapping(bytes32 slhDsaPublicKey => bool)) public isSlhDsaPublicKeyAuthorized;

    constructor(address _midnight) {
        MIDNIGHT = _midnight;
    }

    function isRootRatified(address maker, bytes32 root) external view returns (bool) {
        return ratification[maker][root].isRootRatified;
    }

    function rootNonce(address maker, bytes32 root) external view returns (uint128) {
        return ratification[maker][root].rootNonce;
    }

    function setIsSlhDsaPublicKeyAuthorized(address maker, bytes32 slhDsaPublicKey, bool newIsSlhDsaPublicKeyAuthorized)
        external
    {
        require(maker == msg.sender || IMidnight(MIDNIGHT).isAuthorized(maker, msg.sender), Unauthorized());
        isSlhDsaPublicKeyAuthorized[maker][slhDsaPublicKey] = newIsSlhDsaPublicKeyAuthorized;
        emit SetIsSlhDsaPublicKeyAuthorized(msg.sender, maker, slhDsaPublicKey, newIsSlhDsaPublicKeyAuthorized);
    }

    function setIsRootRatified(address maker, bytes32 root, bool newIsRootRatified) external returns (bytes32) {
        require(maker == msg.sender || IMidnight(MIDNIGHT).isAuthorized(maker, msg.sender), Unauthorized());
        ratification[maker][root].isRootRatified = newIsRootRatified;
        emit SetIsRootRatified(msg.sender, maker, root, newIsRootRatified);
        return SET_IS_ROOT_RATIFIED_SUCCESS;
    }

    /// @dev Permissioned to not let people extract the signature of a batch and start taking before or take even though the batch reverted. Both the caller and the SLH-DSA public key are subject to the same authorization as setIsRootRatified.
    /// @dev Unlike PriceRatifierV1, where a tampered payload recovers an unrelated signer and surfaces as Unauthorized, the SLH-DSA public key is given explicitly here, so tampering surfaces as InvalidSignature.
    function setIsRootRatifiedWithSig(
        address maker,
        bytes32 root,
        uint256 height,
        bool newIsRootRatified,
        uint128 nonce,
        uint256 deadline,
        bytes32 slhDsaPublicKey,
        bytes memory sig
    ) external returns (bytes32) {
        require(maker == msg.sender || IMidnight(MIDNIGHT).isAuthorized(maker, msg.sender), Unauthorized());
        require(deadline >= block.timestamp, DeadlineExpired());
        require(isSlhDsaPublicKeyAuthorized[maker][slhDsaPublicKey], Unauthorized());
        bytes32 hashStruct = keccak256(
            abi.encode(
                SlhDsaHashLib.slhDsaPriceRatifierOfferTreeTypeHash(height),
                maker,
                root,
                newIsRootRatified,
                nonce,
                deadline
            )
        );
        bytes32 digest = keccak256(bytes.concat("\x19\x01", DOMAIN_SEPARATOR(), hashStruct));
        // SlhDsaLib expects PK.seed and PK.root left-aligned in a word, with a zero low half.
        bytes32 pkSeed = bytes32(uint256(slhDsaPublicKey) & ~uint256(type(uint128).max));
        bytes32 pkRoot = bytes32(uint256(slhDsaPublicKey) << 128);
        require(SlhDsaLib.verify(pkSeed, pkRoot, digest, sig), InvalidSignature());
        Ratification memory _ratification = ratification[maker][root];
        if (nonce == _ratification.rootNonce) {
            ratification[maker][root] = Ratification({isRootRatified: newIsRootRatified, rootNonce: nonce + 1});
        } else {
            require(nonce < _ratification.rootNonce, InvalidNonce());
            require(_ratification.isRootRatified == newIsRootRatified, RatifiedStatusChanged());
        }
        emit SetIsRootRatifiedWithSig(
            msg.sender, slhDsaPublicKey, maker, root, height, newIsRootRatified, nonce, _ratification.rootNonce
        );
        return SET_IS_ROOT_RATIFIED_SUCCESS;
    }

    /// forge-lint: disable-next-item(mixed-case-function)
    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, address(this)));
    }

    function isRatified(Offer memory offer, bytes memory ratifierData, address taker) external view returns (bytes32) {
        (bytes32 root, uint256 leafIndex, bytes32[] memory proof, address allowedTaker) =
            abi.decode(ratifierData, (bytes32, uint256, bytes32[], address));
        require(allowedTaker == address(0) || taker == allowedTaker, UnauthorizedTaker());
        require(
            HashLib.isLeaf(root, SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, allowedTaker), leafIndex, proof),
            InvalidProof()
        );
        require(ratification[offer.maker][root].isRootRatified, NotRatified());
        return CALLBACK_SUCCESS;
    }
}
