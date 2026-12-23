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

Manages a collateral token for which only an operator can settle positions.
Borrowers own their Midnight position, so they can use bundles without changes.

All the borrowers share the token.
The operator mints it to borrowers, so that the total supply matches the underlying collateral.
Borrowers can then only return them to the manager, or supply them as collateral on Midnight for themselves, through the allowed bundles.
To exit, they withdraw their collateral to the manager, and the operator burns it.
Markets use this token as their only collateral, and the manager as enter gate and liquidator gate.

To settle a position, the operator first locks it: its debt can't increase, and its collateral can't be withdrawn anymore.
It then calls `settle` with the collateral to seize and the maximum debt to repay.
This liquidates the position at the corresponding price, which realizes bad debt if the collateral doesn't cover the debt at this price, and burns the seized tokens.

The operator is trusted to choose the minted amounts and the settlement amounts honestly.

### `EcrecoverAuthorizer`

Lets an address grant or revoke a Midnight authorization using an EIP-712 signature.
It tracks one nonce per authorizer and rejects expired, replayed, invalid, or unauthorized signatures.

The authorizer must first authorize this contract on Midnight.

### `Log`

An onchain mempool for Midnight.
Its fallback publishes calldata in a `Data` event.
Calldata is limited to 1,000,000 bytes.

### `ManagedCollateral`

Token of a `CollateralManager`, which decides which transfers are allowed.
Only the manager can mint it, and it can only burn its own tokens.

### `ManagedOracle`

Oracle of a `CollateralManager`.
It returns the price of a base oracle, except during a settlement, where the manager sets the price.
This price is in transient storage, so it can't outlive the transaction.

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
