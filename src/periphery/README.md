This folder contains optional helpers for interacting with Midnight.

## Contracts

### `BlueBuyCallback`

A buy callback that uses liquidity supplied on Morpho Blue.

The callback owns the Blue position.
During a Midnight buy, it withdraws the required loan tokens from Blue and approves Midnight to pull them.
The callback data must be the ABI-encoded Blue `MarketParams`.

The owner can grant or revoke permission to manage the callback's Blue position directly with `setAuthorization` or by signature with `setAuthorizationWithSig`.

Anyone authorized to act for the owner on Midnight can trigger this callback through an offer, so the owner should only authorize trusted addresses.

### `BlueBuyCallbackFactory`

Deploys a deterministic `BlueBuyCallback` for an owner using `CREATE2` with a caller-provided salt, so an owner can have several callbacks.
The owner is included in the creation code and combined with the salt, so different owners or salts get different callback addresses.

The factory records callbacks in `callbackOf` and `isBlueBuyCallback`.

### `BlueFallbackRolling`

Permissionlessly refinances a borrower's Midnight debt into a user-selected Morpho Blue market once the Midnight market reaches the configured start timestamp.
It supplies the activated collateral to Blue before, through a callback, borrowing on that Blue market to reward the caller and repay the debt, and withdraw the collateral on Midnight.

Users and accounts they authorize on Midnight may enable multiple fallback configurations per Midnight market. 
Users must authorize the contract on both Midnight and Blue. 
Each configuration selects a Blue market, a Midnight market, start timestamp, end timestamp, caller incentive at start, caller incentive at end, and minimum rollable amount, and can later be disabled. 
The caller incentive is a percentage of the debt, is capped at 100% and increases linearly between start and end. 
The minimum rollable amount is the smallest debt a single roll can migrate, and is bypassed by a roll migrating the whole remaining Midnight debt, so a position can always be closed out. 
A roll requires the borrower to have exactly one activated Midnight collateral, matching the collateral token of the configured Blue market.

### `CollateralManager`

Manages collateral tokens for which only an operator can settle positions.
Borrowers own their Midnight position, so they can use bundles without changes.

Each borrower has its own slot: a token, and an oracle for this token.
The operator sets an issuance cap for each borrower, and the supply of its token can't exceed it.
The token is minted to the borrower, and can then only be transferred to Midnight, the bundles and the manager.
To exit, the borrower withdraws its collateral to the manager, and the operator releases it.
Markets list the slots as collaterals, and use the manager as enter gate and liquidator gate.

To settle a position, the operator freezes the borrower, and calls `settle` with the collateral to seize and the maximum debt to repay.
It liquidates the position at the corresponding price, which realizes bad debt if the collateral doesn't cover the debt at this price, and burns the tokens.
A frozen borrower can't increase its debt, and its tokens can only be transferred to the manager.

The operator is trusted to choose the issuance caps and the settlement amounts honestly.

### `EcrecoverAuthorizer`

Lets an address grant or revoke a Midnight authorization using an EIP-712 signature.
It tracks one nonce per authorizer and rejects expired, replayed, invalid, or unauthorized signatures.

The authorizer must first authorize this contract on Midnight.

### `Log`

An onchain mempool for Midnight.
Its fallback publishes calldata in a `Data` event.
Calldata is limited to 1,000,000 bytes.

### `ManagedCollateral`

Token of a slot.
Only the manager can mint and burn it, and it decides who can receive it.

### `ManagedOracle`

Oracle of a slot.
It returns the price of a base oracle, except during a settlement, where the manager sets the price.
This price is in transient storage, so it can't outlive the transaction.

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
