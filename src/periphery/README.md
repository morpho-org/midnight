This folder contains optional helpers for interacting with Midnight.

## Contracts

### `BlueSwapBuyCallback` and `BlueSwapBuyCallbackFactory`

Funds a Midnight buy in token A by withdrawing the callback's Blue supply in token B directly to a taker-selected `ISwapper`.
The swapper delivers the required A to the callback and returns `CALLBACK_SUCCESS`.
Midnight's subsequent transferFrom enforces payment; pre-existing callback balances may contribute to it.
Nested buys are supported.
Swappers receive tokens, never Blue authorization.
Anyone can `skim` rewards or donations to the owner.

Callback data is `abi.encode(bytes makerData, bytes takerData)`, where maker data is `abi.encode(MarketParams blueMarketParams, uint256 limitPrice)` and taker data is `abi.encode(address swapper, bytes swapData)`.
The price is the Morpho Blue `ORACLE_PRICE_SCALE` (1e36)-scaled minimum raw A units per raw B unit: USDC (6 decimals) to DAI (18 decimals) at parity uses `1e48`, and the reverse uses `1e24`.
Withdrawals round down in the maker's favor.
Positive buys reject a zero price.
Zero buys neither withdraw nor call the swapper, and their taker data may be empty bytes.
`buyerAssetsBound` returns Midnight loan-token units: the minimum of the Blue supply position, market liquidity and Blue's token balance, multiplied by `limitPrice / ORACLE_PRICE_SCALE` and rounded down.

Every positive buy withdraws `sourceAssets = buyerAssets * ORACLE_PRICE_SCALE / limitPrice`, rounded down, to the swapper, or to the callback itself if the swapper is zero.
A zero swapper skips the swap without checking token equality; Midnight's pull still enforces payment.
Same-token offers sign `limitPrice = 1e36` (or higher for a premium), and takers pass `abi.encode(address(0), bytes(""))` as taker data to skip the swap.
At `limitPrice = 1e36`, the bound equals the available Blue assets.
Every successful callback emits `OnBuy(caller, id, buyerAssets, sourceAssets, swapper)`, including zero buys and direct withdrawals; `swapper` is zero when no swap happens.

The owner manages Blue permissions with `setAuthorization`; signature-based authorization is not supported.
Skimming follows `BlueBuyCallback`.
The factory uses owner and salt to deploy deterministically and records `callbackOf` and `isBlueSwapBuyCallback`.

### Exact-input swappers

Swappers use the actual Blue withdrawal and required Midnight payment for each fill.

- `UniswapV3Swapper` takes the original V3 SwapRouter address at deployment and `abi.encode(uint24 fee, address recipient)` as `swapData`. A single hop through a 1 bp pool uses fee `100`.
- `CurveSwapper` takes `abi.encode(address pool, uint8 i, uint8 j, address recipient)`. It checks the direct coin indices with `coins(uint256)` and calls `exchange(int128,int128,uint256,uint256)`. For USDC to USDT on 3pool, use indices 1 and 2.

The callback receives exactly `buyerAssets`. The recipient receives any extra output and unspent input.
These swappers are permissionless. Fund them atomically through the callback, as anyone can spend tokens left on them.
Takers should verify the pool or router and the recipient before submitting a take.

#### 0x AllowanceHolder

Deploy `ZeroExSwapper` with the chain's 0x AllowanceHolder address.
Request a [0x quote](https://docs.0x.org/api-reference/evm-ap-is/swap/allowanceholder-getquote) for the expected Blue withdrawal in base units:

```sh
curl -G https://api.0x.org/swap/allowance-holder/quote \
  -H "0x-api-key: $ZERO_EX_API_KEY" -H "0x-version: v2" \
  -d "chainId=$CHAIN_ID&sellToken=$TOKEN_IN&buyToken=$TOKEN_OUT" \
  -d "taker=$SWAPPER&sellAmount=$AMOUNT_IN&sellEntireBalance=true&slippageBps=10000"
```

Check that `transaction.to` matches `ALLOWANCE_HOLDER`, `transaction.value` is zero and `minBuyAmount` is zero.
The swapper must receive the bought tokens. Encode `swapData = abi.encode(bytes transactionData, address recipient)`
using the unchanged bytes from `transaction.data` and the address that should receive surplus.

[`sellEntireBalance`](https://docs.0x.org/evm/0x-swap-api/additional-topics/sell-entire-balance) lets 0x size the sale at execution. A fixed quote minimum could block a smaller fill,
so `BaseSwapper` checks fresh output against the actual `buyerAssets`. This protects settlement only.
The route may still revert if the fill differs from the quote or other input tokens are already on the swapper,
since the allowance is capped at the current withdrawal.

### `MakerCallbackDataRatifier`

Wraps an existing ratifier so makers commit to maker data while takers choose execution data.

1. **Ratify the offer.** Authorize the wrapper on Midnight and use the inner ratifier's normal offer leaf with `callbackData = makerData` and `ratifier = wrapper`.
2. **Post the offer.** Publish it with `callbackData = makerData` so the order book can hash the posted offer using the inner ratifier's leaf format.
3. **Take the offer.** Treat the posted `callbackData` as `makerData` and set `callbackData = abi.encode(makerData, takerData)` for the call to `Midnight.take`. Keep `makerData` byte-for-byte identical and reuse the original `ratifierData`.

The callback address and maker data remain bound; taker data does not.
Since the leaf includes `offer.ratifier`, direct-inner and wrapper offers are not interchangeable.
Signatures and cancellation use the inner ratifier's domain and state.
The inner ratifier must support forwarded calls.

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

## Libraries

### `TakeAmountsLib`

Converts target buyer or seller asset amounts into the number of units to take from an offer.
It accounts for the offer price, settlement fee, side, and Midnight's rounding behavior.

### `ConsumableUnitsLib`

Returns the number of units needed to fully consume an offer based on its remaining `maxUnits` or `maxAssets`.
