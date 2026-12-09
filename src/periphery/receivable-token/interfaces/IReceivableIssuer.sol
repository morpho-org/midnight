// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

/// @dev What a receivable token needs from its issuer, on top of calling `setMintAllowance`.
interface IReceivableIssuer {
    /// @dev Whether `account` can receive the issuer's tokens.
    function isWhitelisted(address account) external view returns (bool);
}
