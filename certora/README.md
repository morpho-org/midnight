This folder contains the verification of the Midnight protocol using CVL, Certora's Verification Language.

Midnight is a fixed-rate lending protocol, see the repository [`README`](../README.md) and [`src/Midnight.sol`](../src/Midnight.sol) for the protocol itself.
The verified properties are listed below by theme, followed by the verification setup.

# Verified properties

## Core state and invariants

Global invariants on positions, markets and accounting.

- [`Midnight.spec`](specs/Midnight.spec) collects the core accounting invariants.
  Total units always equal the sum of debt plus withdrawable, a user never holds both credit and debt, and a position's pending continuous fee never exceeds its credit.
  Continuous fees stay below `MAX_CONTINUOUS_FEE` at both the default and the market level, and loss factors only ever increase, with each user's bounded by its market's.
  Rules also pin down `take`/`liquidate` input-output consistency: zero inputs give zero outputs, and `take` raises the claimable settlement fee by exactly the buyer/seller spread.
  It also shows that neither credit nor debt can grow once a market's loss factor is maxed out, and that every enabled `LLTV` tier is at most `WAD` while every enabled liquidation cursor is strictly below `WAD`.
- [`BalanceEffects.spec`](specs/BalanceEffects.spec) pins down the exact credit, debt and collateral effect of every entry point.
  It also checks that `updatePosition` syncs a user's stored credit with the up-to-date credit returned by the view, and syncs the user's loss factor and accrual timestamp.
- [`WithdrawableMonotonicity.spec`](specs/WithdrawableMonotonicity.spec) checks how withdrawable assets move: up on `repay` and `liquidate`, down by exactly the amount on `withdraw` and `claimContinuousFee`, and unchanged otherwise.
  It checks the claimable settlement fee the same way: up on `take`, down on `claimSettlementFee`, and unchanged otherwise.
- [`CreatedMarkets.spec`](specs/CreatedMarkets.spec) checks the well-formedness invariants of a created market: a non-empty collateral list, strictly sorted by token, with no zero token, and every entry with an enabled `LLTV` tier, an enabled liquidation cursor, and a `maxLif <= 2 * WAD`.
  Rules add that a market is created by the first interaction of each entry point, can only be created that way, and can never be deleted.
- [`NotCreatedMarket.spec`](specs/NotCreatedMarket.spec) checks the converse: every state field of a market that was never created is empty.
- [`LossFactor.spec`](specs/LossFactor.spec) checks that only `liquidate` changes a market's loss factor, and only when bad debt is realized (total units decrease), and that `updatePosition` syncs the user's `lastLossFactor` to the market's.
  It also checks that the loss-factor arithmetic in `updatePosition` and `liquidate` does not revert on a created market, and that `withdraw` does not revert if the user is authorized, has enough credit, and there is enough liquidity (`withdrawable`) in the market.
- [`UpdateBeforeCredit.spec`](specs/UpdateBeforeCredit.spec) checks that credit is never loaded or stored before `_updatePosition` has run for that position.
- [`UpdatePositionView.spec`](specs/UpdatePositionView.spec) checks the properties of the accrued position view, including that when a user's loss factor and accrual timestamp are current, the view returns the stored credit, and that a user with a saturated loss factor has no credit.
- [`MarketNotReadBeforeCreated.spec`](specs/MarketNotReadBeforeCreated.spec) checks that no code path reads a non-empty market or position field before the market is created (its `tickSpacing` is still zero).
- [`NetCredit.spec`](specs/NetCredit.spec) checks the net credit of a position, its up-to-date credit minus its pending continuous fee.
  Only `withdraw`, `take` and `liquidate` can change it, `withdraw` can only decrease it and leaves other positions untouched, and a `take` moves only the buyer's and the seller's.
  When the buyer-side callback is nonzero, a net credit increase in `take` implies that `take` called `onBuy` on that callback, passing the credited user as `buyer`.
  The callback is any contract the buyer chose, not necessarily the buyer itself.
  When the buyer-side callback is zero, `take` skips `onBuy`, so a net credit increase need not come with an `onBuy` call.
  `liquidate` can only decrease it, and leaves every position untouched as long as it realizes no bad debt on that position's market.
  It also checks that the pending fee is zero once a position has been accrued at or after maturity.
- [`PostMaturityDebt.spec`](specs/PostMaturityDebt.spec) checks that a position's debt can never increase after its market's maturity.
- [`PostMaturityWithdrawable.spec`](specs/PostMaturityWithdrawable.spec) checks that it's not possible to manipulate a market's withdrawable liquidity post maturity: only `withdraw` and `claimContinuousFee` can decrease it, a withdrawal is bounded by the withdrawer's own credit, and `totalUnits` can only shrink once matured.
- [`Reentrancy.spec`](specs/Reentrancy.spec) checks that within a single entry point, external (non-view) calls only happen before the first storage access (read or write) or after the last storage write, so that no external call observes an intermediate state and no write relies on a storage value that the call may have changed.
- [`ReentrancyView.spec`](specs/ReentrancyView.spec) checks that within a single entry point, external view calls only happen before the first storage write or after the last one, so that no view call observes an intermediate state; reads around them are harmless since a view call cannot change the state.
- [`ExternalCalls.spec`](specs/ExternalCalls.spec) lists the message calls of every entry point: how many `CALL`s are made to each address, and which addresses are `STATICCALL`ed.
  For example `withdraw` only calls the loan token, once, and `take` calls the loan token twice and the buyer and seller callbacks if they are set, and only view calls the ratifier, the enter gate and the market's oracles.
  `multicall` only `DELEGATECALL`s Midnight itself, every other entry point makes no other message call, and Midnight never sends ETH nor uses `CALLCODE`.
  Contract creations (the `CREATE2` storing a new market's parameters) are not message calls and are not tracked.
- [`SumOfCreditsAxiomatic.spec`](specs/SumOfCreditsAxiomatic.spec) checks that the sum of all lender's credit values (rescaled according to the math in UpdatePosition to the current loss factor) plus the continuous fee are backed by totalUnits (which is the sum of all recorded debts plus the withdrawable amount).

## Positions health and liquidation

Healthy positions stay healthy, and liquidations only touch liquidatable positions within the incentive bound.

- [`Healthiness.spec`](specs/Healthiness.spec) checks that after any action (except oracle update) a healthy borrower is still healthy, or is liquidation-locked: a transient state that cannot be liquidated and that is always cleared by the end of the transaction.
- [`MaxRepaidHealthy.spec`](specs/MaxRepaidHealthy.spec) checks that an unhealthy borrower liquidated in normal mode is healthy again once the liquidator has repaid `maxRepaid`, the recovery close factor cap.
  `maxRepaid` is rounded up so that repaying up to it always suffices, the roundings of the seized collateral and of the resulting max debt included.
- [`Liquidate.spec`](specs/Liquidate.spec) checks that `liquidate` can only act on a liquidatable position, leaves credit unchanged, and can only decrease the borrower's debt and the seized collateral.
- [`LiquidationProfitability.spec`](specs/LiquidationProfitability.spec) shows that the liquidation is profitable.
- [`LiquidationBoundedByLIF.spec`](specs/LiquidationBoundedByLIF.spec) checks the upper side: liquidation profit is bounded by `maxLif`.
- [`NoDebtWithoutCollateral.spec`](specs/NoDebtWithoutCollateral.spec) checks that a position with an empty collateral bitmap has no debt, unless it is under the transient liquidation lock, together with the lemmas that the lock is clear at every transaction boundary and left unchanged by external calls.
- [`RealizableBadDebt.spec`](specs/RealizableBadDebt.spec) checks that no function other than `liquidate` can increase the realizable bad debt of a position that is not under the liquidation lock, and that `liquidate` decreases the market's total units by exactly the bad debt it realizes.
  It also checks that a healthy position has no realizable bad debt, independently of maturity.
- [`RealizableBadDebtLiquidate.spec`](specs/RealizableBadDebtLiquidate.spec) checks the `liquidate` side: a liquidated position has no realizable bad debt left, and liquidating one position never increases the realizable bad debt of another.
- [`PostDropRealizableBadDebt.spec`](specs/PostDropRealizableBadDebt.spec) checks that liquidating a position at the current price cannot increase the realizable bad debt measured after an oracle price drop, for both of `liquidate`'s input branches (seized and repaid).

## Offers and consumption

How offers are consumed when taken.

- [`Consume.spec`](specs/Consume.spec) checks the `consumed` mapping that tracks how much of each offer has been taken.
  Only `setConsumed` and `take` modify it, and each touches only the targeted `(user, group)` pair.
  It never decreases, and a successful take leaves it at or below the offer's applicable cap, unchanged if already at that cap.
  In units mode, the increase equals the units taken, so a take of an offer with consumed=maxUnits can succeed only with zero units.
  In assets mode, the increase equals the buyer assets for a buy offer and the seller assets for a sell offer, so a take of an offer with consumed=maxAssets can succeed only if that amount is zero.
  The units of such a take are worth less than one asset at the offer price for a buy offer, and the units or the offer price are zero for a sell offer.
- [`EmptyOffer.spec`](specs/EmptyOffer.spec) checks that taking an empty offer always reverts (so the offer tree can be padded with empty offers).
- [`Ratification.spec`](specs/Ratification.spec) checks that every successful take requires the maker to have authorized the ratifier, asks that ratifier to ratify the offer for the taker and gets `CALLBACK_SUCCESS` back, and has a maker distinct from the taker.
- [`SplitPreservesAccounting.spec`](specs/SplitPreservesAccounting.spec) checks that taking `A` units at once leaves the same credit, debt, total units, loss factors, accrual timestamps and continuous fee credit as taking `B` then `C`, with `A = B + C`.
- [`SplitDoesNotPunishMakerOrFavorTaker.spec`](specs/SplitDoesNotPunishMakerOrFavorTaker.spec) checks the asset side of that split: splitting a take never makes the maker pay more or receive less, nor the taker pay less or receive more, up to one wei of rounding.

## Fees

Continuous-fee accrual and settlement-fee rounding stay within their expected bounds.

- [`ContinuousFee.spec`](specs/ContinuousFee.spec) checks continuous-fee changes on `take` and `withdraw`.
  A buyer's pending fee grows by at most `floor(creditIncrease * fee * timeToMaturity / WAD)`, and a seller's pending fee decreases proportionally to the credit it loses.
  The contract's `continuousFeeCredit` grows by exactly the buyer-plus-seller accrued fees, and a `take` leaves third parties' positions and fees unchanged.
- [`SettlementFeeSpread.spec`](specs/SettlementFeeSpread.spec) checks that take rounding always favors the maker (a buyer-maker pays at most `floor(units * offerPrice / WAD)`, a seller-maker receives at least the ceil) and that the buyer/seller spread stays between `floor` and `ceil` of `units * fee / WAD`.
- [`SettlementFeeBoundaries.spec`](specs/SettlementFeeBoundaries.spec) checks that every default and per-market settlement fee stays within its per-index cap.
  A new market inherits its loan token's default fees, only the fee setter can change them, and the fee for any time-to-maturity is enclosed by its two adjacent breakpoint values.

## Authorization, roles and reverts

Who may change state, sign authorizations and hold roles, and how failures propagate.

- [`OnlyAuthorizedCanChange.spec`](specs/OnlyAuthorizedCanChange.spec) checks that an unauthorized caller cannot change a user's credit or debt (outside `liquidate` and `updatePosition`), collateral (outside `liquidate`), `consumed` (outside `take`), or `isAuthorized` entry.
  It also checks that `take` requires the caller to be the taker or authorized by them, and that `setIsAuthorized` changes only the targeted pair.
- [`OnlyAuthorizedCanChangeUpdatedValues.spec`](specs/OnlyAuthorizedCanChangeUpdatedValues.spec) checks the same on the accrued view of a position: outside `liquidate`, an unauthorized caller cannot change a user's updated credit or updated pending fee.
- [`EcrecoverAuthorizer.spec`](specs/EcrecoverAuthorizer.spec) checks signature-based authorization: a successful call increments only the signer's nonce, and an expired deadline, wrong nonce or reused nonce reverts.
- [`Role.spec`](specs/Role.spec) checks both liveness and access control for every role.
  The configurator and only the configurator can reassign each role.
  The fee setter can set market and default settlement and continuous fees, and once a market is created only the fee setter can change the fees.
  The tick-spacing setter and only the tick-spacing setter can set a market's tick spacing.
  The fee claimer and only the fee claimer can claim settlement and continuous fees.
- [`Reverts.spec`](specs/Reverts.spec) checks some failures reasons.
  A reverting or zero-returning collateral oracle blocks `liquidate`, `withdrawCollateral`, `isHealthy` and `take` whenever the borrower has debt.
  The liquidator (resp. enter) gate blocks liquidation (resp. credit increase and debt increase).
  A reverting `transfer`/`transferFrom` or callback (including a wrong return value) makes the calling entry point revert.

## Token transfers

Value cannot leak to unauthorized parties.

- [`Solvency.spec`](specs/Solvency.spec) checks the central solvency invariant: for every token, the contract's balance always covers the sum of collateral, withdrawable and claimable settlement fees.
- [`OnlyExplicitPayerCanLoseTokens.spec`](specs/OnlyExplicitPayerCanLoseTokens.spec) checks that tokens are only ever pulled from an explicit payer.
  In `take`, the payer can only be the `buyerCallback` if it is passed, otherwise it is either the maker for a buy offer, or `msg.sender` for a sell offer.
  In every other entry point, the payer is `msg.sender` or the corresponding callback.

## Collateral bitmap

The collateral bitmap is an optimization: no functional changes compared to the naive algorithm looping over all collaterals.

- [`CollateralBitmap.spec`](specs/CollateralBitmap.spec) checks the per-borrower collateral bitmap.
  A bit is set exactly when there is collateral at that index, and at most `MAX_COLLATERALS_PER_BORROWER` bits are ever set, which bounds the health-check and liquidation loops.
  It also proves the bitmap-optimized `isHealthy` returns the same value, and reverts no more often, than the bitmap-less implementation.
- [`Bitmap.spec`](specs/Bitmap.spec) checks the low-level 128-bit bitmap operations underpinning that abstraction: `setBit`/`clearBit` change exactly the targeted bit, `countBits` is at most 128 and positive when a bit is set, and `msb` returns the largest set bit.

## Library invertibility

Round-trip properties ensuring that helper computations can reach any target amount.

- [`TakeAmountsLibInvertibility.spec`](specs/TakeAmountsLibInvertibility.spec) checks that `TakeAmountsLib.buyerAssetsToUnits` and `sellerAssetsToUnits` are exact inverses of `take`: feeding the returned units back into `take` produces exactly the target buyer (resp. seller) assets.
  Both rules run in [`TakeAmountsLibInvertibility.conf`](confs/TakeAmountsLibInvertibility.conf): the main proofs use 100 Z3 seeds with a 90-second per-seed timeout and no splitting, while their built-in vacuity sanity checks use separate solver settings with a broader portfolio and splitting to depth 10.

## Tick math

Conversion between ticks and prices.

- [`TickToPrice.spec`](specs/TickToPrice.spec) checks the `wExp` exponential underpinning the conversion: its casts, its output bound, and its monotonicity.
  It also checks that `tickToPrice` is zero at tick zero, `WAD` at `maxTick`, at most `WAD` everywhere, and always a multiple of `priceRoundingStep`.
- [`TickToPriceIsMonotonic.spec`](specs/TickToPriceIsMonotonic.spec) checks that `tickToPrice` is non-decreasing, using the `wExp` monotonicity proven in [`TickToPrice.spec`](specs/TickToPrice.spec).
- [`PriceToTick.spec`](specs/PriceToTick.spec) checks that `priceToTick` is monotonic, returns the lowest multiple of the tick spacing whose price is at least the input price (assuming input price is less than `WAD`), and round-trips with `tickToPrice` on multiples of the spacing.

## Fixed-point math

Properties of the fixed-point primitives the protocol relies on.

- [`MulDiv.spec`](specs/MulDiv.spec) proves the algebra of `mulDivDown`/`mulDivUp` that the other specs assume as axioms: correct rounding direction and tight bounds, monotonicity in each argument, behavior on zero, additivity, the down/up inverse relations, and the argument-below-denominator bound.
- [`ExactMath.spec`](specs/ExactMath.spec) checks the LIF/LLTV bounds and inequalities used elsewhere.
- [`NoDivisionByZero.spec`](specs/NoDivisionByZero.spec) checks that division by zero never occur, except for `liquidate` if the liquidated collateral is not activated or has a price of 0.
- [`NoMultiplicationOverflow.spec`](specs/NoMultiplicationOverflow.spec) checks that overflows never occur, assuming that the oracles return bounded prices.

# Verification setup

Verification is performed according to the following modeling conventions:

- loops are modeled as bounded, see the respective configuration files for the specific bounds used.
  This includes the `for` and `while` loops with the `optimistic_loop` flag, but also the hashing loops with the `optimistic_hashing` flag.
- `multicall` is removed, so each rule reasons about a single entry point.
  This is sound because `multicall` can only call functions of the current contract.
  So if all other functions respect an invariant, by induction `multicall` also respects it.
- `mulDivDown`/`mulDivUp` are replaced by ghost functions whose axioms are proven in [`MulDiv.spec`](specs/MulDiv.spec), and shared as [`MulDivAxioms.spec`](specs/MulDivAxioms.spec).
- bitmap operations are replaced by the ghost summaries in [`BitmapSummaries.spec`](specs/BitmapSummaries.spec), justified by [`Bitmap.spec`](specs/Bitmap.spec).
- ERC20 tokens are assumed well-behaved, see the comments in the respective files for more detail.
- unless a property is specifically about callbacks, external calls are assumed not to re-enter Midnight.
  Single-call rules in `BalanceEffects`, `OnlyAuthorizedCanChange`, and `PostDropRealizableBadDebt` use non-reentrant summaries for callbacks and token transfers. `Solvency` also summarizes token transfers and the buy and sell callbacks this way, but separately models flash loan, liquidate, and repay callbacks.
  Callbacks can re-enter in production. [`Reentrancy.spec`](specs/Reentrancy.spec) hooks every `CALL`, including token transfers, and checks that calls occur before the first modeled storage access or after the last modeled write. It abstracts `touchMarket` and `_updatePosition` and excludes the intentional post-call `tExchange` transient lock update.
  At a call after the last modeled write, the outer entry point's modeled storage updates are already done; at an earlier call, no modeled storage has been read or written yet. Each reentrant call is an ordinary entry point subject to the same rules, so reentering via `transfer` or `transferFrom` grants no additional access to Midnight's storage compared to a callback.

# Getting started

Install the `certora-cli` package with `pip install certora-cli`.
To verify a spec, pass its configuration file in the [`certora/confs`](confs) folder to `certoraRun`.
It requires having set the `CERTORAKEY` environment variable to a valid Certora key, and to have `solc-0.8.34` in the PATH.
You can also pass additional arguments, notably to verify a specific rule.
For example, at the root of the repository:

```
certoraRun certora/confs/Healthiness.conf --rule stayHealthyOrLocked
```
