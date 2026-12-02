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

### `ReceivableToken`

An ERC-20 claim on receipts paid to the token contract that can be used as collateral on Midnight.
Each token redeems for one unit of the asset on a first-come, first-served basis while the contract holds enough receipts.

The signer can call `setMintAllowance(account, amount)` directly. Anyone can call `setMintAllowanceWithSig` with the signer's EIP-712 signature over
`SetMintAllowance(uint256 nonce,address account,uint256 amount)` using the token's creation nonce.
The EIP-712 domain uses the chain ID and the factory as verifying contract, so the signer does not need the token address.
An account's allowance can be set only once across both methods. Use `multicall` to submit several allowances in one transaction; if any call reverts, the entire transaction reverts.
An account with a set allowance can call `mint(amount)` to draw it down. An allowance of zero only permits `mint(0)`.
Excess receipts can only be withdrawn by minting within the remaining allowances and redeeming.
Only whitelisted accounts can receive nonzero transfers. Midnight and the token contract are always whitelisted.
The immutable whitelister can permanently whitelist an account with `whitelist(account)`, which emits `Whitelist` on every successful call.
A successful `mint` permanently whitelists the caller and emits `Whitelist` only when first recording the caller.

On markets whose loan token is the asset, borrowers can authorize the token to redeem collateral during repayment.
Liquidators on those markets can use the token as both receiver and callback to redeem seized tokens without holding them.

### `ReceivableTokenFactory`

Anyone can relay the signer's EIP-712 authorization to deploy a `ReceivableToken` using
`CreateReceivableToken(address whitelister,address asset,string name,string symbol,uint256 nonce)`.
The domain uses the chain ID and factory address. Each successful deployment advances `nonces(signer)` by one.
Each token uses the factory's Midnight address, with a nonzero `signer` and a `whitelister` fixed at deployment.
The `CREATE2` salt is `keccak256(abi.encode(signer, nonce))`. The token address can be computed off-chain from the
factory address, this salt, and the hash of the token's creation code. `isReceivableToken(token)` reports whether
the factory has deployed it.
Sign only one set of deployment parameters per nonce: any signed allowances for that nonce apply to whichever authorized deployment is relayed first.

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
