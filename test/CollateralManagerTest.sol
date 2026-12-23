// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {stdError} from "../lib/forge-std/src/Test.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {WAD, ORACLE_PRICE_SCALE, TIME_TO_MAX_LIF} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK} from "../src/libraries/TickLib.sol";
import {UtilsLib} from "../src/libraries/UtilsLib.sol";
import {ERC20Lib} from "../src/periphery/libraries/ERC20Lib.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {CollateralManager} from "../src/periphery/managed-collateral/CollateralManager.sol";
import {ManagedOracle} from "../src/periphery/managed-collateral/ManagedOracle.sol";
import {ManagedCollateral} from "../src/periphery/managed-collateral/ManagedCollateral.sol";
import {ICollateralManager} from "../src/periphery/managed-collateral/interfaces/ICollateralManager.sol";
import {IManagedOracle} from "../src/periphery/managed-collateral/interfaces/IManagedOracle.sol";
import {IManagedCollateral} from "../src/periphery/managed-collateral/interfaces/IManagedCollateral.sol";
import {BaseTest, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {IOracle} from "../src/interfaces/IOracle.sol";

/// @dev Moves collateral like the Midnight bundles: acts for msg.sender, and collateral goes through the bundle.
contract BundleMock {
    IMidnight internal immutable MIDNIGHT;

    constructor(address midnight) {
        MIDNIGHT = IMidnight(midnight);
    }

    function supplyCollateral(Market memory market, uint256 collateralIndex, uint256 assets) external {
        address token = market.collateralParams[collateralIndex].token;
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), assets);
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(market, collateralIndex, assets, msg.sender);
    }

    function supplyCollateralAndSell(
        Offer memory offer,
        uint256 collateralIndex,
        uint256 assets,
        uint256 units,
        address receiver
    ) external {
        address token = offer.market.collateralParams[collateralIndex].token;
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), assets);
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(offer.market, collateralIndex, assets, msg.sender);
        MIDNIGHT.take(offer, hex"", units, msg.sender, receiver, address(0), hex"");
    }

    /// @dev Expects the debt on the source market to be already repaid.
    function moveCollateralAndSell(
        Market memory sourceMarket,
        Offer memory offer,
        uint256 collateralIndex,
        uint256 assets,
        uint256 units
    ) external {
        address token = sourceMarket.collateralParams[collateralIndex].token;
        MIDNIGHT.withdrawCollateral(sourceMarket, collateralIndex, assets, msg.sender, address(this));
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(offer.market, collateralIndex, assets, msg.sender);
        MIDNIGHT.take(offer, hex"", units, msg.sender, msg.sender, address(0), hex"");
    }
}

contract CollateralManagerTest is BaseTest {
    using UtilsLib for uint256;

    uint256 internal constant MANAGED_LLTV = 0.86e18;
    uint256 internal constant COLLATERAL = 10e8;
    uint256 internal constant DEBT = 600_000e6;
    uint256 internal constant MAX_AMOUNT = 1e30;

    address internal owner = makeAddr("owner");
    address internal operator = makeAddr("operator");
    CollateralManager internal manager;
    BundleMock internal bundle;
    ManagedCollateral internal token;
    ManagedCollateral internal otherToken;
    uint256 internal index;
    uint256 internal otherIndex;
    Market internal market;
    Market internal nextMarket;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        midnight.enableLltv(MANAGED_LLTV);
        midnight.enableLiquidationCursor(0);
        bundle = new BundleMock(address(midnight));
        manager = new CollateralManager(address(midnight), address(oracle1), 8, owner, operator);
        setPrice(80_000);

        vm.startPrank(owner);
        manager.setIsBundle(address(bundle), true);
        (address _token,) = manager.createSlot("Borrower", "B");
        (address _otherToken,) = manager.createSlot("Other borrower", "OB");
        manager.createSlot("Unassigned", "U");
        vm.stopPrank();
        token = ManagedCollateral(_token);
        otherToken = ManagedCollateral(_otherToken);

        vm.startPrank(operator);
        manager.assignSlot(address(token), borrower);
        manager.assignSlot(address(otherToken), otherBorrower);
        ERC20Lib.safeApprove(address(loanToken), address(manager), type(uint256).max);
        vm.stopPrank();

        (index, otherIndex) = address(token) < address(otherToken) ? (0, 1) : (1, 0);
        setLiquidationCursor(LIQUIDATION_CURSOR);

        address[2] memory borrowers = [borrower, otherBorrower];
        for (uint256 i = 0; i < 2; i++) {
            vm.startPrank(borrowers[i]);
            midnight.setIsAuthorized(address(bundle), true, borrowers[i]);
            ManagedCollateral borrowerToken = ManagedCollateral(manager.tokenOf(borrowers[i]));
            borrowerToken.approve(address(bundle), type(uint256).max);
            borrowerToken.approve(address(midnight), type(uint256).max);
            vm.stopPrank();
        }
    }

    // helpers.

    /// @dev Sets the price of one token (8 decimals), in units of the loan token (6 decimals).
    function setPrice(uint256 dollars) internal {
        oracle1.setPrice(dollars * 1e6 * ORACLE_PRICE_SCALE / 1e8);
    }

    function setLiquidationCursor(uint256 liquidationCursor) internal {
        delete market;
        market.chainId = block.chainid;
        market.midnight = address(midnight);
        market.loanToken = address(loanToken);
        market.maturity = vm.getBlockTimestamp() + 30 days;
        market.rcfThreshold = type(uint256).max;
        market.enterGate = address(manager);
        market.liquidatorGate = address(manager);
        for (uint256 i = 0; i < 2; i++) {
            address _token = i == index ? address(token) : address(otherToken);
            market.collateralParams
                .push(
                    CollateralParams({
                        token: _token,
                        lltv: MANAGED_LLTV,
                        liquidationCursor: liquidationCursor,
                        oracle: manager.oracleOf(_token)
                    })
                );
        }
        nextMarket = market;
        nextMarket.maturity = market.maturity + 30 days;
        id = toId(market);
    }

    function increaseCapAndMint(address _borrower, uint256 assets) internal {
        vm.startPrank(operator);
        manager.setIssuanceCap(_borrower, manager.issuanceCap(_borrower) + assets);
        manager.mint(_borrower, assets);
        vm.stopPrank();
    }

    function lenderOffer(Market memory _market, uint256 units) internal returns (Offer memory offer) {
        deal(address(loanToken), lender, loanToken.balanceOf(lender) + units);
        offer.market = _market;
        offer.buy = true;
        offer.maker = lender;
        offer.maxUnits = type(uint128).max;
        offer.ratifier = address(dummyRatifier);
        offer.expiry = type(uint256).max;
        offer.tick = MAX_TICK;
        offer.continuousFeeCap = type(uint256).max;
    }

    function openPosition(address _borrower, uint256 collateral, uint256 debt) internal {
        increaseCapAndMint(_borrower, collateral);
        Offer memory offer = lenderOffer(market, debt);
        uint256 collateralIndex = _borrower == borrower ? index : otherIndex;
        vm.prank(_borrower);
        bundle.supplyCollateralAndSell(offer, collateralIndex, collateral, debt, _borrower);
    }

    function freeze(address account) internal {
        vm.prank(operator);
        manager.setIsFrozen(account, true);
    }

    function settle(uint256 seizedAssets, uint256 maxRepaid) internal returns (uint256 repaidUnits, uint256 badDebt) {
        deal(address(loanToken), operator, maxRepaid);
        vm.prank(operator);
        (repaidUnits, badDebt) = manager.settle(market, index, borrower, seizedAssets, maxRepaid);

        assertEq(loanToken.balanceOf(operator), maxRepaid - repaidUnits, "unused loan tokens");
        assertEq(loanToken.balanceOf(address(manager)), 0, "manager loan tokens");
        assertEq(token.balanceOf(address(manager)), 0, "manager tokens");
        assertEq(manager.issuanceCap(borrower), token.totalSupply(), "cap matches supply");
        assertEq(token.balanceOf(address(midnight)), token.totalSupply(), "supply matches collateral");
        assertEq(IManagedOracle(manager.oracleOf(address(token))).price(), oracle1.price(), "price is restored");
    }

    /// @dev Opens a healthy position with fuzzed sizes.
    function openFuzzedPosition(uint256 collateral, uint256 debt) internal returns (uint256, uint256) {
        collateral = bound(collateral, 1e4, MAX_AMOUNT);
        debt = bound(debt, 1e4, MAX_AMOUNT);
        oracle1.setPrice(debt.mulDivUp(WAD, MANAGED_LLTV).mulDivUp(ORACLE_PRICE_SCALE, collateral) * 11 / 10);
        openPosition(borrower, collateral, debt);
        return (collateral, debt);
    }

    // constructor and roles.

    function testConstructor() public {
        vm.expectEmit();
        emit ICollateralManager.Constructor(owner, operator, address(midnight), address(oracle1), 8);
        CollateralManager newManager = new CollateralManager(address(midnight), address(oracle1), 8, owner, operator);
        assertEq(newManager.MIDNIGHT(), address(midnight));
        assertEq(newManager.BASE_ORACLE(), address(oracle1));
        assertEq(newManager.DECIMALS(), 8);
        assertEq(newManager.owner(), owner);
        assertEq(newManager.operator(), operator);
    }

    function testOnlyOwner(address caller) public {
        vm.assume(caller != owner);
        vm.startPrank(caller);
        vm.expectRevert(ICollateralManager.OnlyOwner.selector);
        manager.setOwner(caller);
        vm.expectRevert(ICollateralManager.OnlyOwner.selector);
        manager.setOperator(caller);
        vm.expectRevert(ICollateralManager.OnlyOwner.selector);
        manager.setIsBundle(caller, true);
        vm.expectRevert(ICollateralManager.OnlyOwner.selector);
        manager.createSlot("", "");
        vm.stopPrank();
    }

    function testOnlyOperator(address caller) public {
        vm.assume(caller != operator);
        vm.startPrank(caller);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.assignSlot(address(token), caller);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.setIssuanceCap(borrower, 1);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.release(borrower, borrower, 0);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.setIsFrozen(borrower, false);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.settle(market, index, borrower, 1, 1);
        vm.stopPrank();
    }

    function testSetters(address newOwner, address newOperator, address newBundle, bool newIsBundle) public {
        vm.startPrank(owner);
        vm.expectEmit();
        emit ICollateralManager.SetIsBundle(newBundle, newIsBundle);
        manager.setIsBundle(newBundle, newIsBundle);
        vm.expectEmit();
        emit ICollateralManager.SetOperator(newOperator);
        manager.setOperator(newOperator);
        vm.expectEmit();
        emit ICollateralManager.SetOwner(newOwner);
        manager.setOwner(newOwner);
        vm.stopPrank();

        assertEq(manager.isBundle(newBundle), newIsBundle);
        assertEq(manager.operator(), newOperator);
        assertEq(manager.owner(), newOwner);
    }

    // slots.

    function testCreateSlot() public {
        vm.prank(owner);
        (address newToken, address newOracle) = manager.createSlot("name", "symbol");
        assertEq(manager.oracleOf(newToken), newOracle);
        assertEq(manager.borrowerOf(newToken), address(0));
        assertEq(ManagedCollateral(newToken).name(), "name");
        assertEq(ManagedCollateral(newToken).symbol(), "symbol");
        assertEq(ManagedCollateral(newToken).decimals(), 8);
        assertEq(ManagedCollateral(newToken).MANAGER(), address(manager));
        assertEq(ManagedOracle(newOracle).MANAGER(), address(manager));
        assertEq(ManagedOracle(newOracle).BASE_ORACLE(), address(oracle1));
        assertEq(ManagedOracle(newOracle).price(), oracle1.price());
    }

    function testAssignSlot() public {
        vm.prank(owner);
        (address newToken,) = manager.createSlot("name", "symbol");
        address newBorrower = makeAddr("newBorrower");

        vm.startPrank(operator);
        vm.expectRevert(ICollateralManager.UnknownToken.selector);
        manager.assignSlot(address(loanToken), newBorrower);
        vm.expectRevert(ICollateralManager.BorrowerAlreadyAssigned.selector);
        manager.assignSlot(newToken, borrower);
        vm.expectRevert(ICollateralManager.TokenAlreadyAssigned.selector);
        manager.assignSlot(address(token), newBorrower);
        vm.expectEmit();
        emit ICollateralManager.AssignSlot(newToken, newBorrower);
        manager.assignSlot(newToken, newBorrower);
        vm.stopPrank();

        assertEq(manager.borrowerOf(newToken), newBorrower);
        assertEq(manager.tokenOf(newBorrower), newToken);
    }

    // supply.

    function testMint(uint256 cap, uint256 assets, bool byOperator) public {
        cap = bound(cap, 0, MAX_AMOUNT);
        assets = bound(assets, 0, 2 * MAX_AMOUNT);
        vm.prank(operator);
        manager.setIssuanceCap(borrower, cap);

        vm.prank(byOperator ? operator : borrower);
        if (assets > cap) vm.expectRevert(ICollateralManager.IssuanceCapTooLow.selector);
        manager.mint(borrower, assets);

        assertEq(token.balanceOf(borrower), assets > cap ? 0 : assets);
        assertLe(token.totalSupply(), manager.issuanceCap(borrower));
    }

    function testMintUnauthorized(address caller) public {
        vm.assume(caller != borrower && caller != operator);
        vm.prank(caller);
        vm.expectRevert(ICollateralManager.OnlyBorrowerOrOperator.selector);
        manager.mint(borrower, 0);
    }

    function testUnknownBorrower(address account) public {
        vm.assume(account != borrower && account != otherBorrower);
        vm.startPrank(operator);
        vm.expectRevert(ICollateralManager.UnknownBorrower.selector);
        manager.setIssuanceCap(account, 1);
        vm.expectRevert(ICollateralManager.UnknownBorrower.selector);
        manager.mint(account, 0);
        vm.expectRevert(ICollateralManager.UnknownBorrower.selector);
        manager.release(account, account, 0);
        vm.stopPrank();
    }

    function testSetIssuanceCapBelowSupply(uint256 supply, uint256 newIssuanceCap) public {
        supply = bound(supply, 1, MAX_AMOUNT);
        newIssuanceCap = bound(newIssuanceCap, 0, supply - 1);
        increaseCapAndMint(borrower, supply);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.IssuanceCapTooLow.selector);
        manager.setIssuanceCap(borrower, newIssuanceCap);
    }

    function testRelease(uint256 supply, uint256 assets) public {
        supply = bound(supply, 0, MAX_AMOUNT);
        assets = bound(assets, 0, supply);
        increaseCapAndMint(borrower, supply);
        vm.prank(operator);
        manager.release(borrower, borrower, assets);
        assertEq(token.balanceOf(borrower), supply - assets);
        assertEq(token.totalSupply(), supply - assets);
        assertEq(manager.issuanceCap(borrower), supply - assets);
    }

    function testCannotReleaseFromMidnight() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.CannotReleaseFromMidnight.selector);
        manager.release(borrower, address(midnight), 1);
    }

    // token.

    function testTokenAndOracleOnlyManager(address caller) public {
        vm.assume(caller != address(manager));
        IManagedOracle oracle = IManagedOracle(manager.oracleOf(address(token)));
        vm.startPrank(caller);
        vm.expectRevert(IManagedCollateral.OnlyManager.selector);
        token.mint(caller, 1);
        vm.expectRevert(IManagedCollateral.OnlyManager.selector);
        token.burn(caller, 1);
        vm.expectRevert(IManagedOracle.OnlyManager.selector);
        oracle.startSettlement(1);
        vm.expectRevert(IManagedOracle.OnlyManager.selector);
        oracle.endSettlement();
        vm.stopPrank();
    }

    function testTransfer(address to, uint256 assets) public {
        assets = bound(assets, 0, COLLATERAL);
        increaseCapAndMint(borrower, COLLATERAL);
        address[3] memory allowed = [address(midnight), address(manager), address(bundle)];
        for (uint256 i = 0; i < allowed.length; i++) {
            uint256 snapshot = vm.snapshotState();
            vm.prank(borrower);
            assertTrue(token.transfer(allowed[i], assets));
            assertEq(token.balanceOf(allowed[i]), assets);
            assertEq(token.balanceOf(borrower), COLLATERAL - assets);
            vm.revertToState(snapshot);
            vm.assume(to != allowed[i]);
        }
        vm.prank(borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transfer(to, assets);
    }

    function testTransferFrom(uint256 allowance, uint256 assets) public {
        assets = bound(assets, 0, COLLATERAL);
        increaseCapAndMint(borrower, COLLATERAL);
        vm.prank(borrower);
        token.approve(address(this), allowance);

        if (assets > allowance) vm.expectRevert(stdError.arithmeticError);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transferFrom(borrower, address(manager), assets);

        if (assets <= allowance) {
            assertEq(token.balanceOf(address(manager)), assets);
            assertEq(
                token.allowance(borrower, address(this)),
                allowance == type(uint256).max ? allowance : allowance - assets
            );
        }
    }

    function testWithdrawCollateralReceiver() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.startPrank(borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, index, 1, borrower, borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, index, 1, borrower, otherBorrower);
        midnight.withdrawCollateral(market, index, 1, borrower, address(manager));
        vm.stopPrank();
        assertEq(token.balanceOf(address(manager)), 1);
    }

    function testRepayWithdrawAndRelease() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.startPrank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");
        midnight.withdrawCollateral(market, index, COLLATERAL, borrower, address(manager));
        vm.stopPrank();
        vm.prank(operator);
        manager.release(borrower, address(manager), COLLATERAL);
        assertEq(token.totalSupply(), 0);
        assertEq(manager.issuanceCap(borrower), 0);
    }

    // gates.

    function testGates(address account) public view {
        vm.assume(account != borrower && account != otherBorrower && account != address(manager));
        assertTrue(manager.canIncreaseCredit(account));
        assertFalse(manager.canIncreaseDebt(account));
        assertTrue(manager.canIncreaseDebt(borrower));
        assertFalse(manager.canLiquidate(account));
        assertTrue(manager.canLiquidate(address(manager)));
    }

    function testOnlyManagerLiquidates() public {
        openPosition(borrower, COLLATERAL, DEBT);
        setPrice(60_000);
        assertFalse(midnight.isHealthy(market, id, borrower));
        vm.prank(liquidator);
        vm.expectRevert(IMidnight.LiquidatorGatedFromLiquidating.selector);
        midnight.liquidate(market, index, 1, 0, borrower, false, address(manager), address(0), "");
    }

    // freeze.

    /// @dev Repaying makes the position healthier, but it doesn't allow to withdraw when frozen.
    function testFrozenBorrowerCannotWithdrawCollateral(uint256 repaid, uint256 assets) public {
        repaid = bound(repaid, 0, DEBT);
        assets = bound(assets, 0, COLLATERAL);
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);

        vm.startPrank(borrower);
        midnight.repay(market, repaid, borrower, address(0), "");
        if (!isHealthyAfterWithdraw(DEBT - repaid, COLLATERAL - assets)) {
            vm.expectRevert(IMidnight.UnhealthyBorrower.selector);
        } else {
            vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        }
        // The bundle can receive the token when the borrower is not frozen.
        midnight.withdrawCollateral(market, index, assets, borrower, address(bundle));
        vm.stopPrank();
    }

    function isHealthyAfterWithdraw(uint256 debt, uint256 collateral) internal view returns (bool) {
        return collateral.mulDivDown(oracle1.price(), ORACLE_PRICE_SCALE).mulDivDown(MANAGED_LLTV, WAD) >= debt;
    }

    function testFrozenBorrowerCannotIncreaseDebt() public {
        openPosition(borrower, COLLATERAL, DEBT / 2);
        freeze(borrower);
        Offer memory offer = lenderOffer(market, 1);
        vm.expectRevert(IMidnight.SellerGatedFromIncreasingDebt.selector);
        take(1, borrower, offer);
    }

    /// @dev The collateral can't increase before the settlement.
    function testFrozenBorrowerCannotSupplyCollateral() public {
        openPosition(borrower, COLLATERAL, DEBT);
        increaseCapAndMint(borrower, 1);
        freeze(borrower);
        vm.startPrank(borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.supplyCollateral(market, index, 1, borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        bundle.supplyCollateral(market, index, 1);
        SafeTransferLib.safeTransfer(address(token), address(manager), 1);
        vm.stopPrank();
        assertEq(token.balanceOf(address(manager)), 1);
    }

    function testFreezeDoesNotAffectOthers() public {
        openPosition(borrower, COLLATERAL, DEBT);
        openPosition(otherBorrower, COLLATERAL, DEBT / 2);
        freeze(borrower);
        vm.prank(otherBorrower);
        midnight.withdrawCollateral(market, otherIndex, 1e8, otherBorrower, address(bundle));
        take(1, otherBorrower, lenderOffer(market, 1));
        assertEq(otherToken.balanceOf(address(bundle)), 1e8);
        assertEq(midnight.debt(id, otherBorrower), DEBT / 2 + 1);
    }

    function testUnfreeze() public {
        openPosition(borrower, COLLATERAL, DEBT / 2);
        freeze(borrower);
        vm.prank(operator);
        manager.setIsFrozen(borrower, false);
        vm.prank(borrower);
        midnight.withdrawCollateral(market, index, 1e8, borrower, address(bundle));
        assertEq(token.balanceOf(address(bundle)), 1e8);
    }

    /// @dev If the frozen borrower repays everything, there is nothing to settle, and the collateral can only go to the manager.
    function testRepayEverythingWhenFrozen() public {
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        vm.prank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");

        deal(address(loanToken), operator, DEBT);
        vm.prank(operator);
        vm.expectRevert(IMidnight.NotBorrower.selector);
        manager.settle(market, index, borrower, COLLATERAL, DEBT);

        vm.prank(borrower);
        midnight.withdrawCollateral(market, index, COLLATERAL, borrower, address(manager));
        vm.prank(operator);
        manager.release(borrower, address(manager), COLLATERAL);
        assertEq(token.totalSupply(), 0);
        assertEq(manager.issuanceCap(borrower), 0);
    }

    // settlements: examples.

    /// @dev At 75% LTV, a part of the collateral is seized at a price of 78,000. It is above the liquidation price, so a part of maxRepaid is not used.
    function testSettleHealthyPartial() public {
        setLiquidationCursor(0);
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        uint256 seizedAssets = 3.40659341e8;
        uint256 maxRepaid = seizedAssets * 78_000e6 / 1e8;
        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(badDebt, 0, "bad debt");
        // The liquidation price is 600,000 / (10 * 0.86) = 69,767.44.
        assertApproxEqAbs(repaidUnits, seizedAssets * 69_767.441861e6 / 1e8, 10, "repaid units");
        assertEq(midnight.debt(id, borrower), DEBT - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, index), COLLATERAL - seizedAssets, "collateral");
    }

    /// @dev Everything is seized at a price of 58,000 while the oracle still quotes 72,000: the bad debt is 20,000.
    function testSettleHealthyShortfall() public {
        openPosition(borrower, COLLATERAL, DEBT);
        setPrice(72_000);
        assertTrue(midnight.isHealthy(market, id, borrower));
        freeze(borrower);
        (uint256 repaidUnits, uint256 badDebt) = settle(COLLATERAL, 580_000e6);

        assertEq(repaidUnits, 580_000e6, "repaid units");
        assertEq(badDebt, 20_000e6, "bad debt");
        assertEq(midnight.debt(id, borrower), 0, "debt");
        assertEq(midnight.collateral(id, borrower, index), 0, "collateral");
        assertEq(midnight.withdrawable(id), 580_000e6, "withdrawable");
        (uint128 credit,,) = midnight.updatePositionView(market, id, lender);
        assertApproxEqAbs(credit, 580_000e6, 1, "credit");
    }

    function testSettleEvent() public {
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        deal(address(loanToken), operator, 580_000e6);
        vm.expectEmit(address(manager));
        emit ICollateralManager.Settle(id, borrower, address(token), COLLATERAL, 580_000e6, 580_000e6, 20_000e6);
        vm.prank(operator);
        manager.settle(market, index, borrower, COLLATERAL, 580_000e6);
    }

    // settlements: general properties.

    /// @dev When all the collateral is seized, the bad debt is exactly the debt not covered by maxRepaid.
    function testSettleAllCollateral(
        uint256 collateral,
        uint256 debt,
        uint256 maxRepaid,
        bool zeroCursor,
        uint256 elapsed
    ) public {
        if (zeroCursor) setLiquidationCursor(0);
        (collateral, debt) = openFuzzedPosition(collateral, debt);
        maxRepaid = bound(maxRepaid, 0, 2 * debt);
        vm.warp(vm.getBlockTimestamp() + bound(elapsed, 0, 60 days));
        freeze(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(collateral, maxRepaid);

        assertEq(repaidUnits, min(maxRepaid, debt), "repaid units");
        assertEq(badDebt, debt.zeroFloorSub(maxRepaid), "bad debt");
        assertEq(midnight.debt(id, borrower), 0, "debt");
        assertEq(midnight.collateral(id, borrower, index), 0, "collateral");
        assertEq(midnight.totalUnits(id), repaidUnits, "total units");
    }

    /// @dev Above the price at which the collateral covers the debt, there is no bad debt, and maxRepaid is used up to the liquidation price.
    function testSettlePartial(
        uint256 collateral,
        uint256 debt,
        uint256 seizedAssets,
        uint256 maxRepaid,
        bool zeroCursor
    ) public {
        if (zeroCursor) setLiquidationCursor(0);
        (collateral, debt) = openFuzzedPosition(collateral, debt);
        seizedAssets = bound(seizedAssets, 1, collateral - 1);
        // Above the price at which the collateral covers the debt.
        maxRepaid = bound(maxRepaid, debt.mulDivUp(seizedAssets, collateral) + 1, 2 * debt + 1);
        freeze(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        uint256 lif = maxLif(MANAGED_LLTV, zeroCursor ? 0 : LIQUIDATION_CURSOR);
        uint256 maxRepaidUnits = debt.mulDivDown(seizedAssets, collateral).mulDivDown(WAD * WAD, MANAGED_LLTV * lif);
        assertEq(badDebt, 0, "bad debt");
        assertLe(repaidUnits, min(maxRepaid, debt), "repaid units");
        assertGe(repaidUnits + 2 + debt / 1e15, min(min(maxRepaid, debt), maxRepaidUnits), "repaid enough");
        assertEq(midnight.debt(id, borrower), debt - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, index), collateral - seizedAssets, "collateral");
        assertEq(midnight.lossFactor(id), 0, "loss factor");
    }

    /// @dev Below the price at which the collateral covers the debt, bad debt is realized on the whole position, like in Midnight.
    function testSettlePartialWithBadDebt(uint256 collateral, uint256 debt, uint256 seizedAssets, uint256 maxRepaid)
        public
    {
        (collateral, debt) = openFuzzedPosition(collateral, debt);
        seizedAssets = bound(seizedAssets, 1, collateral - 1);
        uint256 debtOfSeizedAssets = debt.mulDivDown(seizedAssets, collateral);
        vm.assume(debtOfSeizedAssets >= 10);
        maxRepaid = bound(maxRepaid, 0, debtOfSeizedAssets * 9 / 10);
        freeze(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(repaidUnits, maxRepaid, "repaid units");
        uint256 coveredDebt = maxRepaid.mulDivDown(collateral, seizedAssets);
        assertApproxEqAbs(badDebt, debt - coveredDebt, collateral / seizedAssets + 2, "bad debt");
        assertEq(midnight.debt(id, borrower), debt - badDebt - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, index), collateral - seizedAssets, "collateral");
        assertEq(midnight.totalUnits(id), debt - badDebt, "total units");
    }

    /// @dev 4 of the 10 tokens are seized at a price of 55,000, at which the position is worth 550,000: the bad debt is 50,000.
    function testSettlePartialWithBadDebtExample() public {
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        (uint256 repaidUnits, uint256 badDebt) = settle(4e8, 220_000e6);

        assertEq(repaidUnits, 220_000e6, "repaid units");
        assertApproxEqAbs(badDebt, 50_000e6, 5, "bad debt");
        assertApproxEqAbs(midnight.debt(id, borrower), 330_000e6, 5, "debt");
        assertEq(midnight.collateral(id, borrower, index), 6e8, "collateral");
    }

    /// @dev After maturity, partial settlements are not capped by the liquidation price.
    function testSettlePartialPostMaturity(
        uint256 collateral,
        uint256 debt,
        uint256 seizedAssets,
        uint256 maxRepaid,
        uint256 elapsed
    ) public {
        (collateral, debt) = openFuzzedPosition(collateral, debt);
        seizedAssets = bound(seizedAssets, 1, collateral - 1);
        // Up to 10 times the price at which the collateral covers the debt.
        maxRepaid = bound(
            maxRepaid, debt.mulDivUp(seizedAssets, collateral) + 1, 10 * debt.mulDivUp(seizedAssets, collateral) + 1
        );
        vm.warp(market.maturity + bound(elapsed, 1, 2 * TIME_TO_MAX_LIF));
        freeze(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(badDebt, 0, "bad debt");
        assertEq(repaidUnits, min(maxRepaid, debt), "repaid units");
    }

    // settlements: other conditions.

    function testSettleNotFrozen() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.NotFrozen.selector);
        manager.settle(market, index, borrower, COLLATERAL, DEBT);
    }

    function testSettleInconsistentMarket() public {
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        Market memory wrongMarket = market;
        wrongMarket.collateralParams[index].oracle = address(oracle2);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.InconsistentOracle.selector);
        manager.settle(wrongMarket, index, borrower, COLLATERAL, DEBT);

        wrongMarket.collateralParams[index].token = address(collateralToken1);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.UnknownToken.selector);
        manager.settle(wrongMarket, index, borrower, COLLATERAL, DEBT);
    }

    /// @dev The base oracle is not used by settlements.
    function testSettleWithRevertingBaseOracle() public {
        openPosition(borrower, COLLATERAL, DEBT);
        freeze(borrower);
        deal(address(loanToken), operator, DEBT);
        vm.mockCallRevert(address(oracle1), abi.encodeCall(IOracle.price, ()), "");
        vm.prank(operator);
        (uint256 repaidUnits,) = manager.settle(market, index, borrower, COLLATERAL, DEBT);
        assertEq(repaidUnits, DEBT);
    }

    /// @dev Tokens supplied on behalf of another account can be settled too, but both accounts should be frozen.
    function testSettleTokensSuppliedOnBehalf() public {
        increaseCapAndMint(borrower, COLLATERAL);
        vm.prank(otherBorrower);
        midnight.setIsAuthorized(borrower, true, otherBorrower);
        vm.prank(borrower);
        midnight.supplyCollateral(market, index, COLLATERAL, otherBorrower);
        take(DEBT, otherBorrower, lenderOffer(market, DEBT));

        deal(address(loanToken), operator, DEBT);
        freeze(otherBorrower);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.NotFrozen.selector);
        manager.settle(market, index, otherBorrower, COLLATERAL, DEBT);

        freeze(borrower);
        vm.prank(operator);
        manager.settle(market, index, otherBorrower, COLLATERAL, DEBT);
        assertEq(midnight.debt(id, otherBorrower), 0);
        assertEq(manager.issuanceCap(borrower), 0);
        assertEq(token.totalSupply(), 0);
    }

    // rolling.

    function testRoll(bool frozen) public {
        openPosition(borrower, COLLATERAL, DEBT);
        Offer memory offer = lenderOffer(nextMarket, DEBT);
        if (frozen) freeze(borrower);
        vm.startPrank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");
        if (frozen) vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        bundle.moveCollateralAndSell(market, offer, index, COLLATERAL, DEBT);
        vm.stopPrank();
        assertEq(midnight.collateral(toId(nextMarket), borrower, index), frozen ? 0 : COLLATERAL);
        assertEq(midnight.debt(toId(nextMarket), borrower), frozen ? 0 : DEBT);
    }
}
