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

### `ReceivableTokenFactory`

Deploys deterministic receivable tokens with `CREATE2` and records them in `isReceivableToken`.
Anyone can create a token and is its issuer. The creator chooses the settler, the asset, the name, the symbol and a salt.
The token address can be computed offchain before deployment using CREATE2 with the factory as deployer, the salt, and the hash of the token creation bytecode followed by its ABI-encoded constructor arguments.
Verifiers should check `isReceivableToken(token)` on the expected factory and that the token's `issuer` and `settler` are the expected ones.

### `ReceivableToken`

An ERC-20 claim on a receivable that is paid in one settlement and can be used as Midnight collateral.
Until settlement, the issuer sets how many tokens each account can mint. Accounts can mint within their allowance before or after settlement.
The settler sends the assets paid for the receivable to the token, then calls `settle` once with their amount, which can be less or more than one unit of the asset per token.
Once settled, every token redeems for the same share of the settled assets, counting the mint allowances left at settlement. Nothing redeems before settlement.
An account can use `mintAndRedeem` to collect the share of the allowance it did not mint.
Only whitelisted accounts can receive nonzero transfers. Midnight and the token itself are always whitelisted; the issuer, which must implement `isWhitelisted`, whitelists the others.
On markets whose loan token is the asset, the token can redeem collateral during repayment or liquidation once settled.

### `ReceivableQueueFactory`

Deploys deterministic queues with `CREATE2` and records them in `isQueue`.
Verifiers should check `isReceivableToken(token)` on the expected token factory, `isQueue(token.issuer())` on the expected queue factory, and that `IReceivableQueue(token.issuer()).signer()` is the expected signer.

### `ReceivableQueue`

Issuer and settler of receivable tokens for a payer that reports signed net settlements and pays them in full.
Receives payments at a fixed address. The owner is set at creation and can transfer ownership or change the beneficiary without changing where payments are sent.
The owner can permanently allow an account to receive any current or future token from this queue. Transferring ownership leaves existing entries in place.
Anyone can call `submitReport` to relay a queue-bound signed report in nonce order.
Negative amounts carry forward as a deficit; any remaining positive amount becomes the borrow power of a new token.
The queue creates the token through the token factory, with the nonce as salt and in its name and symbol, and holds its mint allowance.
Only the queue's current beneficiary can mint, through the queue, up to the token's remaining borrow power, including on tokens created before a beneficiary change.
Minting whitelists the beneficiary on the queue. Changing the beneficiary does not move existing balances or remove whitelisting.
The beneficiary can use `mintAndRedeem` to collect the funds of a settled token they did not borrow against.
Anyone can settle tokens with the queue's balance, oldest first. A token is only settled in full, so its tokens redeem one for one. Payments that do not cover the next token stay in the queue for future settlements.

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
