// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

interface IReceivableTokenFactory {
    // forgefmt: disable-start
    event Constructor(address indexed midnight, address indexed caller);
    event CreateToken(address indexed token, address indexed issuer, bytes32 salt);
    // forgefmt: disable-end

    function midnight() external view returns (address);
    function isReceivableToken(address token) external view returns (bool);
    function createToken(address settler, address asset, string memory name, string memory symbol, bytes32 salt)
        external
        returns (address token);
}
