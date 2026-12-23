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

    function supplyCollateral(Market memory market, uint256 assets) external {
        address token = market.collateralParams[0].token;
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), assets);
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(market, 0, assets, msg.sender);
    }

    function supplyCollateralAndSell(Offer memory offer, uint256 assets, uint256 units, address receiver) external {
        address token = offer.market.collateralParams[0].token;
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), assets);
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(offer.market, 0, assets, msg.sender);
        MIDNIGHT.take(offer, hex"", units, msg.sender, receiver, address(0), hex"");
    }

    /// @dev Expects the debt on the source market to be already repaid.
    function moveCollateralAndSell(Market memory sourceMarket, Offer memory offer, uint256 assets, uint256 units)
        external
    {
        address token = sourceMarket.collateralParams[0].token;
        MIDNIGHT.withdrawCollateral(sourceMarket, 0, assets, msg.sender, address(this));
        ERC20Lib.safeApprove(token, address(MIDNIGHT), assets);
        MIDNIGHT.supplyCollateral(offer.market, 0, assets, msg.sender);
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
    IManagedOracle internal oracle;
    Market internal market;
    Market internal nextMarket;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        midnight.enableLltv(MANAGED_LLTV);
        midnight.enableLiquidationCursor(0);
        bundle = new BundleMock(address(midnight));
        manager = new CollateralManager(address(midnight), address(oracle1), "Token", "T", 8, owner, operator);
        token = ManagedCollateral(manager.TOKEN());
        oracle = IManagedOracle(manager.ORACLE());
        setPrice(80_000);
        setLiquidationCursor(LIQUIDATION_CURSOR);

        vm.prank(owner);
        manager.setIsBundle(address(bundle), true);

        vm.startPrank(operator);
        manager.setIsBorrower(borrower, true);
        manager.setIsBorrower(otherBorrower, true);
        ERC20Lib.safeApprove(address(loanToken), address(manager), type(uint256).max);
        vm.stopPrank();

        address[2] memory borrowers = [borrower, otherBorrower];
        for (uint256 i = 0; i < 2; i++) {
            vm.startPrank(borrowers[i]);
            midnight.setIsAuthorized(address(bundle), true, borrowers[i]);
            token.approve(address(bundle), type(uint256).max);
            token.approve(address(midnight), type(uint256).max);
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
        market.collateralParams
            .push(
                CollateralParams({
                    token: address(token),
                    lltv: MANAGED_LLTV,
                    liquidationCursor: liquidationCursor,
                    oracle: address(oracle)
                })
            );
        nextMarket = market;
        nextMarket.maturity = market.maturity + 30 days;
        id = toId(market);
    }

    function mint(address _borrower, uint256 assets) internal {
        vm.prank(operator);
        manager.mint(_borrower, assets);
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
        mint(_borrower, collateral);
        Offer memory offer = lenderOffer(market, debt);
        vm.prank(_borrower);
        bundle.supplyCollateralAndSell(offer, collateral, debt, _borrower);
    }

    function removeBorrower(address account) internal {
        vm.prank(operator);
        manager.setIsBorrower(account, false);
    }

    function lock(address account) internal {
        vm.prank(operator);
        manager.lock(id, account);
    }

    function assertLocked(uint256 index, bytes32 lockedId, address account, uint256 collateral) internal view {
        (bytes32 _id, address _borrower, uint256 _collateral) = manager.lockedPositions(index);
        assertEq(_id, lockedId, "locked id");
        assertEq(_borrower, account, "locked borrower");
        assertEq(_collateral, collateral, "locked collateral");
    }

    function assertNumberOfLocks(uint256 number) internal {
        if (number > 0) manager.lockedPositions(number - 1);
        vm.expectRevert();
        manager.lockedPositions(number);
    }

    function settle(uint256 seizedAssets, uint256 maxRepaid) internal returns (uint256 repaidUnits, uint256 badDebt) {
        uint256 supplyBefore = token.totalSupply();
        uint256 returnedBefore = token.balanceOf(address(manager));
        uint256 collateralBefore = midnight.collateral(id, borrower, 0);
        deal(address(loanToken), operator, maxRepaid);
        vm.prank(operator);
        (repaidUnits, badDebt) = manager.settle(market, borrower, seizedAssets, maxRepaid);

        if (seizedAssets == type(uint256).max) seizedAssets = collateralBefore;
        assertEq(loanToken.balanceOf(operator), maxRepaid - repaidUnits, "unused loan tokens");
        assertEq(loanToken.balanceOf(address(manager)), 0, "manager loan tokens");
        assertEq(token.totalSupply(), supplyBefore - seizedAssets, "supply");
        assertEq(token.balanceOf(address(manager)), returnedBefore, "returned tokens");
        assertEq(midnight.collateral(id, borrower, 0), collateralBefore - seizedAssets, "collateral");
        assertEq(oracle.price(), oracle1.price(), "price is restored");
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
        uint256 nonce = vm.getNonce(address(this));
        address newAddress = vm.computeCreateAddress(address(this), nonce);
        address newToken = vm.computeCreateAddress(newAddress, 1);
        address newOracle = vm.computeCreateAddress(newAddress, 2);
        vm.expectEmit();
        emit ICollateralManager.Constructor(owner, operator, address(midnight), address(oracle1), newToken, newOracle);
        CollateralManager newManager =
            new CollateralManager(address(midnight), address(oracle1), "name", "symbol", 8, owner, operator);

        assertEq(newManager.MIDNIGHT(), address(midnight));
        assertEq(newManager.TOKEN(), newToken);
        assertEq(newManager.ORACLE(), newOracle);
        assertEq(newManager.owner(), owner);
        assertEq(newManager.operator(), operator);

        assertEq(ManagedCollateral(newToken).MANAGER(), newAddress);
        assertEq(ManagedCollateral(newToken).name(), "name");
        assertEq(ManagedCollateral(newToken).symbol(), "symbol");
        assertEq(ManagedCollateral(newToken).decimals(), 8);
        assertEq(ManagedCollateral(newToken).totalSupply(), 0);

        assertEq(IManagedOracle(newOracle).MANAGER(), newAddress);
        assertEq(IManagedOracle(newOracle).BASE_ORACLE(), address(oracle1));
        assertEq(IManagedOracle(newOracle).price(), oracle1.price());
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
        vm.stopPrank();
    }

    function testOnlyOperator(address caller) public {
        vm.assume(caller != operator);
        vm.startPrank(caller);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.setIsBorrower(caller, true);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.mint(caller, 1);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.burn(0);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.lock(id, borrower);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.unlock(id, borrower);
        vm.expectRevert(ICollateralManager.OnlyOperator.selector);
        manager.settle(market, borrower, 1, 1);
        vm.stopPrank();
    }

    function testSetters(address newOwner, address newOperator, address account, bool newIsBundle, bool newIsBorrower)
        public
    {
        vm.prank(operator);
        vm.expectEmit();
        emit ICollateralManager.SetIsBorrower(account, newIsBorrower);
        manager.setIsBorrower(account, newIsBorrower);

        vm.startPrank(owner);
        vm.expectEmit();
        emit ICollateralManager.SetIsBundle(account, newIsBundle);
        manager.setIsBundle(account, newIsBundle);
        vm.expectEmit();
        emit ICollateralManager.SetOperator(newOperator);
        manager.setOperator(newOperator);
        vm.expectEmit();
        emit ICollateralManager.SetOwner(newOwner);
        manager.setOwner(newOwner);
        vm.stopPrank();

        assertEq(manager.isBorrower(account), newIsBorrower);
        assertEq(manager.isBundle(account), newIsBundle);
        assertEq(manager.operator(), newOperator);
        assertEq(manager.owner(), newOwner);
    }

    // token.

    function testMint(address account, uint256 assets) public {
        vm.expectEmit();
        emit ICollateralManager.Mint(account, assets);
        vm.expectEmit();
        emit IManagedCollateral.Transfer(address(0), account, assets);
        mint(account, assets);
        assertEq(token.balanceOf(account), assets);
        assertEq(token.totalSupply(), assets);
    }

    /// @dev Only returned tokens can be burned.
    function testBurn(uint256 minted, uint256 returned, uint256 burned) public {
        returned = bound(returned, 0, minted);
        burned = bound(burned, 0, minted);
        mint(borrower, minted);
        vm.prank(borrower);
        assertTrue(token.transfer(address(manager), returned));

        vm.prank(operator);
        if (burned > returned) {
            vm.expectRevert(stdError.arithmeticError);
        } else {
            vm.expectEmit();
            emit ICollateralManager.Burn(burned);
            vm.expectEmit();
            emit IManagedCollateral.Transfer(address(manager), address(0), burned);
        }
        manager.burn(burned);

        if (burned > returned) burned = 0;
        assertEq(token.totalSupply(), minted - burned);
        assertEq(token.balanceOf(address(manager)), returned - burned);
        assertEq(token.balanceOf(borrower), minted - returned);
    }

    function testTokenOnlyManager(address caller) public {
        vm.assume(caller != address(manager));
        vm.startPrank(caller);
        vm.expectRevert(IManagedCollateral.OnlyManager.selector);
        token.mint(caller, 1);
        vm.expectRevert(IManagedCollateral.OnlyManager.selector);
        token.burn(0);
        vm.stopPrank();
    }

    function testOracleOnlyManager(address caller) public {
        vm.assume(caller != address(manager));
        vm.startPrank(caller);
        vm.expectRevert(IManagedOracle.OnlyManager.selector);
        oracle.startSettlement(1);
        vm.expectRevert(IManagedOracle.OnlyManager.selector);
        oracle.endSettlement();
        vm.stopPrank();
    }

    /// @dev Tokens only move to the manager, and from accounts to bundles to Midnight and back.
    function testCanTransfer(address account, address otherAccount) public {
        address otherBundle = makeAddr("otherBundle");
        vm.assume(account != address(manager) && account != address(midnight));
        vm.assume(account != address(bundle) && account != otherBundle);
        vm.assume(otherAccount != address(manager) && otherAccount != address(midnight));
        vm.assume(otherAccount != address(bundle) && otherAccount != otherBundle);
        vm.prank(owner);
        manager.setIsBundle(otherBundle, true);

        address[3] memory froms = [account, address(bundle), address(midnight)];
        address[5] memory tos = [address(manager), otherAccount, address(bundle), otherBundle, address(midnight)];
        bool[5][3] memory allowed =
            [[true, false, true, true, false], [true, false, false, false, true], [true, false, true, true, false]];
        for (uint256 i = 0; i < froms.length; i++) {
            for (uint256 j = 0; j < tos.length; j++) {
                assertEq(manager.canTransfer(froms[i], tos[j]), allowed[i][j]);
            }
        }
    }

    function testTransfer(address to, uint256 assets) public {
        assets = bound(assets, 0, COLLATERAL);
        mint(borrower, COLLATERAL);
        bool allowed = to == address(manager) || to == address(bundle);
        uint256 balanceBefore = token.balanceOf(to);

        vm.prank(borrower);
        if (allowed) {
            vm.expectEmit();
            emit IManagedCollateral.Transfer(borrower, to, assets);
        } else {
            vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        }
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transfer(to, assets);

        if (allowed) {
            assertEq(token.balanceOf(to), balanceBefore + assets);
            assertEq(token.balanceOf(borrower), COLLATERAL - assets);
        }
    }

    function testTransferToAllowed(bool toManager, uint256 assets) public {
        testTransfer(toManager ? address(manager) : address(bundle), assets);
    }

    function testTransferMoreThanBalance(uint256 assets) public {
        assets = bound(assets, COLLATERAL + 1, type(uint256).max);
        mint(borrower, COLLATERAL);
        vm.prank(borrower);
        vm.expectRevert(stdError.arithmeticError);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transfer(address(manager), assets);
    }

    function testTransferFrom(uint256 allowance, uint256 assets) public {
        assets = bound(assets, 0, COLLATERAL);
        mint(borrower, COLLATERAL);
        vm.prank(borrower);
        vm.expectEmit();
        emit IManagedCollateral.Approval(borrower, address(this), allowance);
        token.approve(address(this), allowance);

        if (assets > allowance) vm.expectRevert(stdError.arithmeticError);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transferFrom(borrower, address(bundle), assets);

        if (assets <= allowance) {
            assertEq(token.balanceOf(address(bundle)), assets);
            assertEq(token.balanceOf(borrower), COLLATERAL - assets);
            assertEq(
                token.allowance(borrower, address(this)),
                allowance == type(uint256).max ? allowance : allowance - assets
            );
        }
    }

    /// @dev Otherwise a borrower could supply its tokens on behalf of another one.
    function testCannotSupplyDirectly() public {
        mint(borrower, COLLATERAL);
        vm.prank(otherBorrower);
        midnight.setIsAuthorized(borrower, true, otherBorrower);
        vm.startPrank(borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.supplyCollateral(market, 0, COLLATERAL, borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.supplyCollateral(market, 0, COLLATERAL, otherBorrower);
        vm.stopPrank();
    }

    function testWithdrawCollateralReceiver() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.startPrank(borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, 0, 1, borrower, borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, 0, 1, borrower, otherBorrower);
        midnight.withdrawCollateral(market, 0, 1, borrower, address(manager));
        vm.stopPrank();
        assertEq(token.balanceOf(address(manager)), 1);
        assertEq(token.totalSupply(), COLLATERAL);
    }

    /// @dev Returned tokens are still counted in the supply until the operator burns them.
    function testRepayReturnAndBurn() public {
        openPosition(borrower, COLLATERAL, DEBT);
        vm.startPrank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");
        midnight.withdrawCollateral(market, 0, COLLATERAL, borrower, address(manager));
        vm.stopPrank();
        assertEq(token.totalSupply(), COLLATERAL);
        vm.prank(operator);
        manager.burn(COLLATERAL);
        assertEq(token.totalSupply(), 0);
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
        midnight.liquidate(market, 0, 1, 0, borrower, false, address(manager), address(0), "");
    }

    // removed borrowers.

    function testRemovedBorrowerCannotIncreaseDebt() public {
        openPosition(borrower, COLLATERAL, DEBT / 2);
        openPosition(otherBorrower, COLLATERAL, DEBT / 2);
        removeBorrower(borrower);
        Offer memory offer = lenderOffer(market, 1);
        vm.expectRevert(IMidnight.SellerGatedFromIncreasingDebt.selector);
        take(1, borrower, offer);
        take(1, otherBorrower, offer);
        assertEq(midnight.debt(id, otherBorrower), DEBT / 2 + 1);

        vm.prank(operator);
        manager.setIsBorrower(borrower, true);
        take(1, borrower, lenderOffer(market, 1));
        assertEq(midnight.debt(id, borrower), DEBT / 2 + 1);
    }

    // locks.

    function testLock() public {
        openPosition(borrower, COLLATERAL, DEBT / 2);
        vm.expectEmit();
        emit ICollateralManager.SetIsBorrower(borrower, false);
        vm.expectEmit();
        emit ICollateralManager.Lock(id, borrower, COLLATERAL);
        lock(borrower);

        assertNumberOfLocks(1);
        assertLocked(0, id, borrower, COLLATERAL);
        assertFalse(manager.isBorrower(borrower));
        Offer memory offer = lenderOffer(market, 1);
        vm.expectRevert(IMidnight.SellerGatedFromIncreasingDebt.selector);
        take(1, borrower, offer);
    }

    /// @dev The collateral can't be withdrawn, no matter who withdraws, where to, and how much is repaid.
    function testLockedCollateralCannotBeWithdrawn(uint256 repaid, uint256 withdrawn, bool byAuthorized, bool toManager)
        public
    {
        repaid = bound(repaid, 0, DEBT);
        address authorized = makeAddr("authorized");
        openPosition(borrower, COLLATERAL, DEBT);
        vm.startPrank(borrower);
        midnight.setIsAuthorized(authorized, true, borrower);
        midnight.repay(market, repaid, borrower, address(0), "");
        vm.stopPrank();
        // Such that the position stays healthy.
        uint256 minCollateral =
            (DEBT - repaid).mulDivUp(WAD, MANAGED_LLTV).mulDivUp(ORACLE_PRICE_SCALE, oracle1.price());
        withdrawn = bound(withdrawn, 1, COLLATERAL - minCollateral);
        address receiver = toManager ? address(manager) : address(bundle);
        lock(borrower);

        vm.prank(byAuthorized ? authorized : borrower);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, 0, withdrawn, borrower, receiver);

        vm.prank(operator);
        manager.unlock(id, borrower);
        vm.prank(byAuthorized ? authorized : borrower);
        midnight.withdrawCollateral(market, 0, withdrawn, borrower, receiver);
        assertEq(token.balanceOf(receiver), withdrawn);
    }

    function testCollateralSuppliedAfterLockIsNotLocked(uint256 supplied) public {
        supplied = bound(supplied, 1, MAX_AMOUNT);
        openPosition(borrower, COLLATERAL, DEBT);
        mint(borrower, supplied);
        lock(borrower);

        vm.startPrank(borrower);
        bundle.supplyCollateral(market, supplied);
        vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
        midnight.withdrawCollateral(market, 0, supplied + 1, borrower, address(manager));
        midnight.withdrawCollateral(market, 0, supplied, borrower, address(manager));
        vm.stopPrank();
        assertLocked(0, id, borrower, COLLATERAL);
    }

    function testAlreadyLocked() public {
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        vm.startPrank(operator);
        vm.expectRevert(ICollateralManager.AlreadyLocked.selector);
        manager.lock(id, borrower);
        manager.lock(toId(nextMarket), borrower);
        manager.unlock(id, borrower);
        manager.lock(id, borrower);
        vm.stopPrank();
        assertNumberOfLocks(2);
    }

    function testLockDoesNotAffectOtherPositions() public {
        openPosition(borrower, COLLATERAL, DEBT);
        openPosition(otherBorrower, COLLATERAL, DEBT);
        mint(borrower, COLLATERAL);
        vm.prank(borrower);
        bundle.supplyCollateral(nextMarket, COLLATERAL);
        lock(borrower);

        // The position of the same borrower on another market.
        vm.prank(borrower);
        midnight.withdrawCollateral(nextMarket, 0, COLLATERAL, borrower, address(manager));

        // The position of another borrower.
        Offer memory offer = lenderOffer(nextMarket, DEBT);
        vm.startPrank(otherBorrower);
        midnight.withdrawCollateral(market, 0, 1e8, otherBorrower, address(manager));
        midnight.repay(market, DEBT, otherBorrower, address(0), "");
        bundle.moveCollateralAndSell(market, offer, COLLATERAL - 1e8, DEBT);
        vm.stopPrank();
        assertEq(midnight.collateral(toId(nextMarket), otherBorrower, 0), COLLATERAL - 1e8);
        assertEq(midnight.collateral(id, borrower, 0), COLLATERAL);
    }

    function testUnlock(uint256 unlocked) public {
        unlocked = bound(unlocked, 0, 2);
        openPosition(borrower, COLLATERAL, DEBT);
        openPosition(otherBorrower, 2 * COLLATERAL, DEBT);
        bytes32[3] memory ids = [id, id, toId(nextMarket)];
        address[3] memory borrowers = [borrower, otherBorrower, borrower];
        uint256[3] memory collaterals = [COLLATERAL, 2 * COLLATERAL, 0];
        vm.startPrank(operator);
        for (uint256 i = 0; i < 3; i++) {
            manager.lock(ids[i], borrowers[i]);
            assertLocked(i, ids[i], borrowers[i], collaterals[i]);
        }

        vm.expectEmit();
        emit ICollateralManager.Unlock(ids[unlocked], borrowers[unlocked]);
        manager.unlock(ids[unlocked], borrowers[unlocked]);
        vm.expectRevert(ICollateralManager.NotLocked.selector);
        manager.unlock(ids[unlocked], borrowers[unlocked]);
        vm.stopPrank();

        assertNumberOfLocks(2);
        for (uint256 i = 0; i < 2; i++) {
            uint256 expected = i == unlocked ? 2 : i;
            assertLocked(i, ids[expected], borrowers[expected], collaterals[expected]);
        }
        assertFalse(manager.isBorrower(borrowers[unlocked]));
    }

    function testSettleAllUnlocks(bool useMax) public {
        openPosition(borrower, COLLATERAL, DEBT);
        openPosition(otherBorrower, COLLATERAL, DEBT);
        lock(borrower);
        lock(otherBorrower);

        deal(address(loanToken), operator, DEBT);
        vm.expectEmit();
        emit ICollateralManager.Unlock(id, borrower);
        vm.prank(operator);
        manager.settle(market, borrower, useMax ? type(uint256).max : COLLATERAL, DEBT);

        assertNumberOfLocks(1);
        assertLocked(0, id, otherBorrower, COLLATERAL);
        assertFalse(manager.isBorrower(borrower));
    }

    function testUnlockNotLocked() public {
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.NotLocked.selector);
        manager.unlock(id, borrower);
    }

    /// @dev If the borrower repays everything, there is nothing to settle, and its tokens are burned once it returned them.
    function testLockedBorrowerRepaysEverything() public {
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        vm.prank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");

        deal(address(loanToken), operator, DEBT);
        vm.startPrank(operator);
        vm.expectRevert(IMidnight.NotBorrower.selector);
        manager.settle(market, borrower, COLLATERAL, DEBT);
        manager.unlock(id, borrower);
        vm.stopPrank();

        vm.prank(borrower);
        midnight.withdrawCollateral(market, 0, COLLATERAL, borrower, address(manager));
        vm.prank(operator);
        manager.burn(COLLATERAL);
        assertEq(token.totalSupply(), 0);
    }

    /// @dev Settlements decrease the locked collateral, and what was supplied after the lock is still not locked.
    function testLockAfterSettle(uint256 supplied, uint256 seizedAssets) public {
        supplied = bound(supplied, 0, COLLATERAL);
        seizedAssets = bound(seizedAssets, 1, COLLATERAL + supplied);
        openPosition(otherBorrower, COLLATERAL, DEBT);
        lock(otherBorrower);
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        mint(borrower, supplied);
        vm.prank(borrower);
        bundle.supplyCollateral(market, supplied);

        settle(seizedAssets, seizedAssets * 80_000e6 / 1e8);

        uint256 locked = COLLATERAL.zeroFloorSub(seizedAssets);
        uint256 withdrawable = COLLATERAL + supplied - seizedAssets - locked;
        assertLocked(0, id, otherBorrower, COLLATERAL);
        assertNumberOfLocks(locked > 0 ? 2 : 1);
        if (locked > 0) assertLocked(1, id, borrower, locked);

        uint256 debt = midnight.debt(id, borrower);
        vm.startPrank(borrower);
        midnight.repay(market, debt, borrower, address(0), "");
        midnight.withdrawCollateral(market, 0, withdrawable, borrower, address(manager));
        if (locked > 0) {
            vm.expectRevert(IManagedCollateral.TransferNotAllowed.selector);
            midnight.withdrawCollateral(market, 0, 1, borrower, address(manager));
        }
        vm.stopPrank();
        assertEq(midnight.collateral(id, borrower, 0), locked);
    }

    // settlements: examples.

    /// @dev At 75% LTV, a part of the collateral is seized at a price of 78,000. It is above the liquidation price, so a part of maxRepaid is not used.
    function testSettleHealthyPartial() public {
        setLiquidationCursor(0);
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        uint256 seizedAssets = 3.40659341e8;
        uint256 maxRepaid = seizedAssets * 78_000e6 / 1e8;
        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(badDebt, 0, "bad debt");
        // The liquidation price is 600,000 / (10 * 0.86) = 69,767.44.
        assertApproxEqAbs(repaidUnits, seizedAssets * 69_767.441861e6 / 1e8, 10, "repaid units");
        assertEq(midnight.debt(id, borrower), DEBT - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, 0), COLLATERAL - seizedAssets, "collateral");
    }

    /// @dev Everything is seized at a price of 58,000 while the oracle still quotes 72,000: the bad debt is 20,000.
    function testSettleHealthyShortfall() public {
        openPosition(borrower, COLLATERAL, DEBT);
        setPrice(72_000);
        assertTrue(midnight.isHealthy(market, id, borrower));
        lock(borrower);
        (uint256 repaidUnits, uint256 badDebt) = settle(COLLATERAL, 580_000e6);

        assertEq(repaidUnits, 580_000e6, "repaid units");
        assertEq(badDebt, 20_000e6, "bad debt");
        assertEq(midnight.debt(id, borrower), 0, "debt");
        assertEq(midnight.collateral(id, borrower, 0), 0, "collateral");
        assertEq(midnight.withdrawable(id), 580_000e6, "withdrawable");
        (uint128 credit,,) = midnight.updatePositionView(market, id, lender);
        assertApproxEqAbs(credit, 580_000e6, 1, "credit");
    }

    function testSettleEvent() public {
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        deal(address(loanToken), operator, 580_000e6);
        vm.expectEmit(address(manager));
        emit ICollateralManager.Settle(id, borrower, COLLATERAL, 580_000e6, 580_000e6, 20_000e6);
        vm.prank(operator);
        manager.settle(market, borrower, COLLATERAL, 580_000e6);
    }

    // settlements: general properties.

    /// @dev When all the collateral is seized, the bad debt is exactly the debt not covered by maxRepaid.
    function testSettleAllCollateral(
        uint256 collateral,
        uint256 debt,
        uint256 maxRepaid,
        bool zeroCursor,
        uint256 elapsed,
        bool useMax
    ) public {
        if (zeroCursor) setLiquidationCursor(0);
        (collateral, debt) = openFuzzedPosition(collateral, debt);
        maxRepaid = bound(maxRepaid, 0, 2 * debt);
        vm.warp(vm.getBlockTimestamp() + bound(elapsed, 0, 60 days));
        lock(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(useMax ? type(uint256).max : collateral, maxRepaid);

        assertEq(repaidUnits, min(maxRepaid, debt), "repaid units");
        assertEq(badDebt, debt.zeroFloorSub(maxRepaid), "bad debt");
        assertEq(midnight.debt(id, borrower), 0, "debt");
        assertEq(midnight.collateral(id, borrower, 0), 0, "collateral");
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
        lock(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        uint256 lif = maxLif(MANAGED_LLTV, zeroCursor ? 0 : LIQUIDATION_CURSOR);
        uint256 maxRepaidUnits = debt.mulDivDown(seizedAssets, collateral).mulDivDown(WAD * WAD, MANAGED_LLTV * lif);
        assertEq(badDebt, 0, "bad debt");
        assertLe(repaidUnits, min(maxRepaid, debt), "repaid units");
        assertGe(repaidUnits + 2 + debt / 1e15, min(min(maxRepaid, debt), maxRepaidUnits), "repaid enough");
        assertEq(midnight.debt(id, borrower), debt - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, 0), collateral - seizedAssets, "collateral");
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
        lock(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(repaidUnits, maxRepaid, "repaid units");
        uint256 coveredDebt = maxRepaid.mulDivDown(collateral, seizedAssets);
        assertApproxEqAbs(badDebt, debt - coveredDebt, collateral / seizedAssets + 2, "bad debt");
        assertEq(midnight.debt(id, borrower), debt - badDebt - repaidUnits, "debt");
        assertEq(midnight.collateral(id, borrower, 0), collateral - seizedAssets, "collateral");
        assertEq(midnight.totalUnits(id), debt - badDebt, "total units");
    }

    /// @dev 4 of the 10 tokens are seized at a price of 55,000, at which the position is worth 550,000: the bad debt is 50,000.
    function testSettlePartialWithBadDebtExample() public {
        openPosition(borrower, COLLATERAL, DEBT);
        lock(borrower);
        (uint256 repaidUnits, uint256 badDebt) = settle(4e8, 220_000e6);

        assertEq(repaidUnits, 220_000e6, "repaid units");
        assertApproxEqAbs(badDebt, 50_000e6, 5, "bad debt");
        assertApproxEqAbs(midnight.debt(id, borrower), 330_000e6, 5, "debt");
        assertEq(midnight.collateral(id, borrower, 0), 6e8, "collateral");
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
        lock(borrower);

        (uint256 repaidUnits, uint256 badDebt) = settle(seizedAssets, maxRepaid);

        assertEq(badDebt, 0, "bad debt");
        assertEq(repaidUnits, min(maxRepaid, debt), "repaid units");
    }

    // settlements: other conditions.

    /// @dev The borrower changes its position just before the settlement, which still seizes all its collateral.
    function testSettleAllAfterChange(uint256 withdrawn, uint256 supplied) public {
        withdrawn = bound(withdrawn, 0, 1e8);
        supplied = bound(supplied, 0, COLLATERAL);
        openPosition(borrower, COLLATERAL, DEBT);
        mint(borrower, COLLATERAL);
        removeBorrower(borrower);
        vm.startPrank(borrower);
        midnight.withdrawCollateral(market, 0, withdrawn, borrower, address(manager));
        bundle.supplyCollateral(market, supplied);
        vm.stopPrank();

        (uint256 repaidUnits, uint256 badDebt) = settle(type(uint256).max, 580_000e6);

        assertEq(repaidUnits, 580_000e6, "repaid units");
        assertEq(badDebt, 20_000e6, "bad debt");
        assertEq(midnight.debt(id, borrower), 0, "debt");
        assertEq(midnight.collateral(id, borrower, 0), 0, "collateral");
        assertEq(token.balanceOf(address(manager)), withdrawn, "returned");
        assertEq(token.totalSupply(), COLLATERAL - supplied + withdrawn, "supply");
    }

    /// @dev The lock is not required.
    function testSettleNotLocked() public {
        openPosition(borrower, COLLATERAL, DEBT);
        (uint256 repaidUnits,) = settle(4e8, 220_000e6);
        assertEq(repaidUnits, 220_000e6);
        assertNumberOfLocks(0);
    }

    function testSettleDoesNotAffectOthers() public {
        openPosition(borrower, COLLATERAL, DEBT);
        openPosition(otherBorrower, COLLATERAL, DEBT);
        lock(borrower);
        settle(COLLATERAL, 300_000e6);

        assertEq(midnight.debt(id, otherBorrower), DEBT, "debt");
        assertEq(midnight.collateral(id, otherBorrower, 0), COLLATERAL, "collateral");
        assertTrue(midnight.isHealthy(market, id, otherBorrower), "healthy");
        assertEq(token.totalSupply(), COLLATERAL, "supply");
    }

    function testSettleInconsistentMarket() public {
        openPosition(borrower, COLLATERAL, DEBT);
        Market memory wrongMarket = market;
        wrongMarket.collateralParams[0].oracle = address(oracle2);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.InconsistentMarket.selector);
        manager.settle(wrongMarket, borrower, COLLATERAL, DEBT);

        wrongMarket.collateralParams[0].oracle = address(oracle);
        wrongMarket.collateralParams[0].token = address(collateralToken1);
        vm.prank(operator);
        vm.expectRevert(ICollateralManager.InconsistentMarket.selector);
        manager.settle(wrongMarket, borrower, COLLATERAL, DEBT);
    }

    /// @dev The base oracle is not used by settlements.
    function testSettleWithRevertingBaseOracle() public {
        openPosition(borrower, COLLATERAL, DEBT);
        removeBorrower(borrower);
        deal(address(loanToken), operator, DEBT);
        vm.mockCallRevert(address(oracle1), abi.encodeCall(IOracle.price, ()), "");
        vm.prank(operator);
        (uint256 repaidUnits,) = manager.settle(market, borrower, COLLATERAL, DEBT);
        assertEq(repaidUnits, DEBT);
    }

    // rolling.

    function testRoll(bool removed) public {
        openPosition(borrower, COLLATERAL, DEBT);
        Offer memory offer = lenderOffer(nextMarket, DEBT);
        if (removed) removeBorrower(borrower);
        vm.startPrank(borrower);
        midnight.repay(market, DEBT, borrower, address(0), "");
        if (removed) vm.expectRevert(IMidnight.SellerGatedFromIncreasingDebt.selector);
        bundle.moveCollateralAndSell(market, offer, COLLATERAL, DEBT);
        vm.stopPrank();
        assertEq(midnight.collateral(toId(nextMarket), borrower, 0), removed ? 0 : COLLATERAL);
        assertEq(midnight.debt(toId(nextMarket), borrower), removed ? 0 : DEBT);
    }
}
