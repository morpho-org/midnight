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
It supplies the activated collateral to Blue before, through a callback, borrowing against it on Blue to reward the caller, repay the debt and withdraw the collateral on Midnight.

Users and accounts they authorize on Midnight may enable multiple fallback configurations per Midnight market. 
Users must authorize the contract on both Midnight and Blue. 
Each configuration selects a Blue market, a Midnight market, start timestamp, end timestamp, caller incentive at start, caller incentive at end, and minimum rollable amount, and can later be disabled. 
The caller incentive is a percentage of the debt, is capped at 100% and increases linearly between start and end. 
The minimum rollable amount is the smallest debt a single roll can migrate, and is bypassed by a roll migrating the whole remaining Midnight debt, so a position can always be closed out. 
A roll requires the borrower to have exactly one activated Midnight collateral, matching the collateral token of the configured Blue market.

### `EcrecoverAuthorizer`

Lets an address grant or revoke a Midnight authorization using an EIP-712 signature.
It tracks one nonce per authorizer and rejects expired, replayed, invalid, or unauthorized signatures.

The authorizer must first authorize this contract on Midnight.

### `Log`

An onchain mempool for Midnight.
Its fallback publishes calldata in a `Data` event.
Calldata is limited to 1,000,000 bytes.

### `ReceivableQueueFactory`

Deploys deterministic queues with `CREATE2` and records them and their tokens in `isQueue` and `isReceivableToken`.
Verifiers should check `isReceivableToken(token)` on the expected factory and that `IReceivableQueue(token.queue()).signer()` is the expected signer.

### `ReceivableQueue`

Receives payments at a fixed address. The owner is set at creation and can transfer ownership or change the beneficiary without changing where payments are sent.
The owner can permanently allow an account to receive any current or future token from this queue. Transferring ownership leaves existing entries in place.
Anyone can call `submitReport` to relay a queue-bound signed report in nonce order.
Negative amounts carry forward as a deficit; any remaining positive amount becomes the borrow power of a new token.
The queue deploys and initializes the token with its borrow power and nonce in the same transaction, then registers it with the factory.
The token address can be computed offchain before deployment using CREATE2 with the queue as deployer, the nonce as salt, and the hash of the token creation bytecode used by that queue.
Anyone can route the queue's balance to tokens oldest first. Excess payments stay in the queue for future settlements.

### `ReceivableToken`

An ERC-20 claim on a settlement that can be used as Midnight collateral.
The queue's current beneficiary and its authorized operators can mint to the beneficiary, up to the token's remaining borrow power.
Any account can grant or revoke an operator on the queue with `setIsAuthorized`. An operator can redeem that account's tokens to any receiver, and a current beneficiary's operator can also use `mintAndRedeem` to direct newly minted proceeds to any receiver.
Changing the beneficiary switches whose operators can mint, without moving balances, removing whitelisting, or revoking operators' access to redeem the former beneficiary's own tokens.
Only whitelisted accounts can receive nonzero transfers. Tokens redeem one for one, first come, first served while funded.
Midnight and the token itself are always whitelisted. Minting whitelists the beneficiary on that token only, unless the queue already allows the account.
On markets whose loan token is the asset, the token can redeem collateral during repayment or liquidation.

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
