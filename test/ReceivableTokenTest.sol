// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {WAD} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK, TickLib} from "../src/libraries/TickLib.sol";
import {UtilsLib} from "../src/libraries/UtilsLib.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {BaseTest, LLTV, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {predictReceivableTokenAddress} from "./helpers/PredictReceivableTokenAddress.sol";
import {IERC20} from "../src/periphery/receivable-token/interfaces/IERC20.sol";
import {IReceivableIssuer} from "../src/periphery/receivable-token/interfaces/IReceivableIssuer.sol";
import {IReceivableToken} from "../src/periphery/receivable-token/interfaces/IReceivableToken.sol";
import {IReceivableTokenFactory} from "../src/periphery/receivable-token/interfaces/IReceivableTokenFactory.sol";

/// @dev The test contract is the issuer of the tokens it creates.
contract ReceivableTokenTest is BaseTest, IReceivableIssuer {
    using UtilsLib for uint256;

    uint256 internal constant SUPPLY = 1_000e18;
    uint256 internal constant TICK = MAX_TICK - 400; // price < 1, multiple of the default tick spacing.

    address internal settler = makeAddr("settler");
    address internal stranger = makeAddr("stranger");
    address internal minter;

    mapping(address account => bool) public isWhitelisted;

    IReceivableTokenFactory internal factory;
    IReceivableToken internal token;
    IReceivableToken internal otherToken;
    uint256 internal maturity;

    function setUp() public override {
        super.setUp();
        minter = borrower;
        midnight.enableLltv(WAD);
        maturity = vm.getBlockTimestamp() + 30 days;

        // Midnight's test tokens do not expose decimals.
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(18)));
        factory = IReceivableTokenFactory(deployCode("ReceivableTokenFactory.sol", abi.encode(address(midnight))));
        token = IReceivableToken(factory.createToken(settler, address(loanToken), "Receivable A", "rA", 0));
        otherToken = IReceivableToken(factory.createToken(settler, address(loanToken), "Receivable B", "rB", 0));
        token.setMintAllowance(minter, SUPPLY);
        isWhitelisted[minter] = true;
        isWhitelisted[lender] = true;

        deal(address(loanToken), lender, 10 * SUPPLY);
        deal(address(loanToken), settler, 10 * SUPPLY);
        vm.prank(minter);
        token.approve(address(midnight), type(uint256).max);
    }

    /// HELPERS ///

    function _predict(address issuer, string memory name, string memory symbol, bytes32 salt)
        internal
        view
        returns (address)
    {
        return predictReceivableTokenAddress(
            address(factory), address(midnight), issuer, settler, address(loanToken), name, symbol, salt
        );
    }

    function _market() internal view returns (Market memory) {
        return _market(WAD);
    }

    function _market(uint256 lltv) internal view returns (Market memory) {
        CollateralParams[] memory collateralParams = new CollateralParams[](1);
        collateralParams[0] = CollateralParams({
            token: address(token), lltv: lltv, liquidationCursor: LIQUIDATION_CURSOR, oracle: address(oracle1)
        });
        return Market({
            chainId: block.chainid,
            midnight: address(midnight),
            loanToken: address(loanToken),
            collateralParams: collateralParams,
            maturity: maturity,
            rcfThreshold: 1e18,
            enterGate: address(0),
            liquidatorGate: address(0)
        });
    }

    function _buyOffer(Market memory market) internal view returns (Offer memory offer) {
        offer.market = market;
        offer.buy = true;
        offer.maker = lender;
        offer.maxUnits = type(uint128).max;
        offer.continuousFeeCap = type(uint256).max;
        offer.ratifier = address(dummyRatifier);
        offer.expiry = type(uint256).max;
        offer.tick = TICK;
    }

    function _mint(uint256 amount) internal {
        vm.prank(minter);
        token.mint(amount, minter);
    }

    /// @dev Pays `assets` for the whole receivable: `SUPPLY` settles every token at one unit of the asset.
    function _settle(uint256 assets) internal {
        vm.prank(settler);
        SafeTransferLib.safeTransfer(address(loanToken), address(token), assets);
        vm.prank(settler);
        token.settle(assets);
    }

    /// ERC20 ///

    function testTransferFromAllowance(uint256 amount) public {
        amount = bound(amount, 0, SUPPLY);
        _mint(SUPPLY);
        vm.prank(minter);
        token.approve(stranger, SUPPLY);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(minter, stranger, SUPPLY - amount);
        vm.prank(stranger);
        token.transferFrom(minter, lender, amount);
        assertEq(token.allowance(minter, stranger), SUPPLY - amount, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InsufficientAllowance.selector);
        token.transferFrom(minter, lender, SUPPLY - amount + 1);
    }

    function testTransferFromUnlimitedAllowance(uint256 amount) public {
        amount = bound(amount, 0, SUPPLY);
        _mint(SUPPLY);
        vm.prank(minter);
        token.approve(stranger, type(uint256).max);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(minter, stranger, type(uint256).max);
        vm.prank(stranger);
        token.transferFrom(minter, lender, amount);
        assertEq(token.allowance(minter, stranger), type(uint256).max, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");
    }

    /// CREATION ///

    function testCreateToken() public {
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(6)));
        address predicted = _predict(stranger, "Receivable C", "rC", bytes32(uint256(1)));
        assertFalse(factory.isReceivableToken(predicted), "not registered");

        vm.expectEmit(predicted);
        emit IReceivableToken.Constructor(
            address(midnight), stranger, settler, address(loanToken), 6, "Receivable C", "rC"
        );
        vm.expectEmit(address(factory));
        emit IReceivableTokenFactory.CreateToken(predicted, stranger, bytes32(uint256(1)));
        vm.prank(stranger);
        IReceivableToken created = IReceivableToken(
            factory.createToken(settler, address(loanToken), "Receivable C", "rC", bytes32(uint256(1)))
        );

        assertEq(address(created), predicted, "address");
        assertTrue(factory.isReceivableToken(predicted), "registered");
        assertEq(factory.midnight(), address(midnight), "factory midnight");
        assertEq(created.midnight(), address(midnight), "midnight");
        assertEq(created.issuer(), stranger, "issuer is the caller");
        assertEq(created.settler(), settler, "settler");
        assertEq(created.asset(), address(loanToken), "asset");
        assertEq(created.decimals(), 6, "decimals mirror the asset");
        assertEq(created.name(), "Receivable C", "name");
        assertEq(created.symbol(), "rC", "symbol");
        assertEq(created.settlementSupply(), 0, "not settled");

        // The same parameters cannot be deployed twice by the same issuer.
        vm.prank(stranger);
        vm.expectRevert();
        factory.createToken(settler, address(loanToken), "Receivable C", "rC", bytes32(uint256(1)));
    }

    function testCreateTokenRequiresAssetDecimals() public {
        vm.clearMockedCalls();
        vm.expectRevert();
        factory.createToken(settler, address(loanToken), "Receivable C", "rC", 0);
    }

    function testTouchMarketBeforeTokenDeployment() public {
        Market memory market = _market();
        address predicted = _predict(address(this), "Receivable C", "rC", 0);
        assertEq(predicted.code.length, 0, "not deployed");
        market.collateralParams[0].token = predicted;
        assertEq(midnight.touchMarket(market), toId(market), "market id");
        assertEq(
            factory.createToken(settler, address(loanToken), "Receivable C", "rC", 0), predicted, "market collateral"
        );
    }

    /// MINT ALLOWANCE ///

    function testSetMintAllowance() public {
        assertEq(token.mintAllowance(minter), SUPPLY, "allowance");
        assertEq(token.totalMintAllowance(), SUPPLY, "total");

        vm.expectEmit(address(token));
        emit IReceivableToken.SetMintAllowance(stranger, 300e18);
        token.setMintAllowance(stranger, 300e18);
        assertEq(token.totalMintAllowance(), SUPPLY + 300e18, "total after increase");

        _mint(400e18);
        token.setMintAllowance(minter, 100e18);
        assertEq(token.mintAllowance(minter), 100e18, "lowered");
        assertEq(token.totalMintAllowance(), 400e18, "total after decrease");
        assertEq(token.totalSupply(), 400e18, "minted tokens are kept");
    }

    function testSetMintAllowanceOnlyIssuer() public {
        vm.prank(settler);
        vm.expectRevert(IReceivableToken.NotIssuer.selector);
        token.setMintAllowance(settler, 1);
    }

    function testSetMintAllowanceAfterSettlement() public {
        _settle(SUPPLY);
        vm.expectRevert(IReceivableToken.AlreadySettled.selector);
        token.setMintAllowance(minter, 0);
    }

    /// MINT ///

    function testMint(uint256 amount) public {
        amount = bound(amount, 1, SUPPLY);
        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(minter, minter, amount);
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(0), minter, amount);
        _mint(amount);
        assertEq(token.balanceOf(minter), amount, "balance");
        assertEq(token.totalSupply(), amount, "supply");
        assertEq(token.mintAllowance(minter), SUPPLY - amount, "allowance");
        assertEq(token.totalMintAllowance(), SUPPLY - amount, "total allowance");
    }

    function testMintUpToAllowance() public {
        _mint(600e18);
        _mint(400e18);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        token.mint(1, minter);
    }

    function testMintToReceiver() public {
        vm.prank(minter);
        token.mint(1, lender);
        assertEq(token.balanceOf(lender), 1, "receiver");
        assertEq(token.balanceOf(minter), 0, "caller");

        vm.prank(minter);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        token.mint(1, stranger);
    }

    function testMintWithoutAllowance() public {
        vm.prank(lender);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        token.mint(1, lender);

        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        otherToken.mint(1, minter);
    }

    function testMintAfterSettlement() public {
        _settle(SUPPLY);
        _mint(SUPPLY);
        assertEq(token.balanceOf(minter), SUPPLY, "balance");
        assertEq(token.settlementSupply(), SUPPLY, "settlement supply unchanged");
    }

    /// SETTLE ///

    function testSettle(uint256 minted, uint256 assets) public {
        minted = bound(minted, 0, SUPPLY);
        assets = bound(assets, 0, 2 * SUPPLY);
        _mint(minted);

        vm.prank(settler);
        SafeTransferLib.safeTransfer(address(loanToken), address(token), assets);
        vm.expectEmit(address(token));
        emit IReceivableToken.Settle(assets, SUPPLY);
        vm.prank(settler);
        token.settle(assets);
        assertEq(token.settlementAssets(), assets, "assets");
        assertEq(token.settlementSupply(), SUPPLY, "minted tokens and unused allowances");
        assertEq(token.cash(), assets, "cash");
        assertEq(token.previewRedeem(SUPPLY), assets, "the whole supply redeems for the settled assets");
    }

    function testSettleOnlySettler() public {
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.NotSettler.selector);
        token.settle(0);
    }

    function testSettleRequiresCash() public {
        vm.prank(settler);
        SafeTransferLib.safeTransfer(address(loanToken), address(token), 100e18);
        vm.prank(settler);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.settle(100e18 + 1);
    }

    function testSettleOnce() public {
        _settle(SUPPLY);
        vm.prank(settler);
        vm.expectRevert(IReceivableToken.AlreadySettled.selector);
        token.settle(0);
    }

    function testSettleWithoutSupply() public {
        vm.prank(settler);
        vm.expectRevert(IReceivableToken.NoSupply.selector);
        otherToken.settle(0);
    }

    /// REDEEM ///

    function testRedeem(uint256 assets, uint256 amount) public {
        assets = bound(assets, 0, 2 * SUPPLY);
        amount = bound(amount, 1, SUPPLY);
        _mint(amount);
        vm.prank(minter);
        token.transfer(lender, amount);
        _settle(assets);

        uint256 redeemed = amount.mulDivDown(assets, SUPPLY);
        assertEq(token.previewRedeem(amount), redeemed, "preview");
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(lender, address(0), amount);
        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(lender, stranger, amount, redeemed);
        vm.prank(lender);
        assertEq(token.redeem(amount, stranger), redeemed, "returned");

        assertEq(loanToken.balanceOf(stranger), redeemed, "receiver cash");
        assertEq(token.totalSupply(), 0, "supply");
        assertEq(token.cash(), assets - redeemed, "cash backs the unused allowance");
    }

    function testRedeemSharesShortfall() public {
        // Every holder takes the same haircut, whatever the order of the redemptions.
        _mint(SUPPLY);
        vm.prank(minter);
        token.transfer(lender, 400e18);
        _settle(900e18);

        vm.prank(minter);
        assertEq(token.redeem(600e18, minter), 540e18, "first redeemer");
        vm.prank(lender);
        assertEq(token.redeem(400e18, stranger), 360e18, "last redeemer");
        assertEq(token.cash(), 0, "cash");
    }

    function testRedeemNeverExceedsSettlement(uint256 assets, uint256 first, uint256 second) public {
        assets = bound(assets, 0, 2 * SUPPLY);
        first = bound(first, 0, SUPPLY);
        second = bound(second, 0, SUPPLY - first);
        _settle(assets);

        vm.startPrank(minter);
        uint256 redeemed = token.mintAndRedeem(first, minter) + token.mintAndRedeem(second, minter);
        redeemed += token.mintAndRedeem(SUPPLY - first - second, minter);
        vm.stopPrank();
        assertLe(redeemed, assets, "redeemed at most the settled assets");
        assertLe(assets - redeemed, 2, "rounding dust");
    }

    function testRedeemBeforeSettlement() public {
        _mint(1);
        deal(address(loanToken), address(token), 1);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.NotSettled.selector);
        token.redeem(1, minter);
    }

    function testRedeemInsufficientBalance() public {
        _mint(1);
        _settle(SUPPLY);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientBalance.selector);
        token.redeem(2, minter);
    }

    function testRedeemSettledAtZero() public {
        _mint(SUPPLY);
        _settle(0);
        vm.prank(minter);
        assertEq(token.redeem(SUPPLY, minter), 0, "nothing to redeem");
        assertEq(token.totalSupply(), 0, "supply");
    }

    /// MINT AND REDEEM ///

    function testMintAndRedeem() public {
        _mint(300e18);
        _settle(900e18);

        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(minter, address(token), 200e18);
        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(minter, stranger, 200e18, 180e18);
        vm.prank(minter);
        assertEq(token.mintAndRedeem(200e18, stranger), 180e18, "returned");
        assertEq(loanToken.balanceOf(stranger), 180e18, "collected");
        assertEq(token.mintAllowance(minter), 500e18, "allowance");
        assertEq(token.totalSupply(), 300e18, "supply");
        assertEq(token.cash(), 720e18, "cash backs the outstanding tokens and allowance");

        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        token.mintAndRedeem(500e18 + 1, stranger);
    }

    function testMintAndRedeemBeforeSettlement() public {
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.NotSettled.selector);
        token.mintAndRedeem(1, minter);
        assertEq(token.mintAllowance(minter), SUPPLY, "allowance unchanged");
    }

    function testMintAndRedeemNeedsNoWhitelisting() public {
        token.setMintAllowance(stranger, SUPPLY);
        _settle(2 * SUPPLY);
        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        token.mint(1, stranger);
        vm.prank(stranger);
        assertEq(token.mintAndRedeem(SUPPLY, stranger), SUPPLY, "collected");
    }

    /// WHITELIST ///

    function testWhitelistFollowsIssuer() public {
        assertFalse(token.isWhitelisted(stranger), "not whitelisted");
        isWhitelisted[stranger] = true;
        assertTrue(token.isWhitelisted(stranger), "whitelisted");
        assertTrue(otherToken.isWhitelisted(stranger), "whitelisted on the issuer's other token");
    }

    function testNonWhitelistedCannotReceive() public {
        _mint(1);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        token.transfer(stranger, 1);

        // Zero-value transfers succeed for any account.
        vm.prank(minter);
        token.transfer(stranger, 0);
    }

    function testTokenAndMidnightAreWhitelisted() public view {
        assertTrue(token.isWhitelisted(address(token)), "token whitelisted");
        assertTrue(token.isWhitelisted(address(midnight)), "midnight whitelisted");
    }

    /// REPAYMENTS ///

    function _repayThroughToken(Market memory market, uint256 units) internal {
        vm.prank(minter);
        midnight.repay(market, units, minter, address(token), abi.encode(uint256(0)));
    }

    function _authorizeRepay() internal {
        vm.prank(minter);
        midnight.setIsAuthorized(address(token), true, minter);
    }

    function testFullRepayThroughToken() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndSettle(market);
        uint256 balanceBefore = loanToken.balanceOf(minter);
        _authorizeRepay();

        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(token), address(0), units);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemRepaid(id, minter, units, units);
        _repayThroughToken(market, units);

        assertEq(midnight.debt(id, minter), 0, "debt repaid");
        assertEq(midnight.collateral(id, minter, 0), collateral - units, "remaining collateral");
        assertEq(token.balanceOf(address(token)), 0, "tokens burned");
        assertEq(token.totalSupply(), collateral - units, "supply");
        assertEq(token.cash(), SUPPLY - units, "cash");
        assertEq(loanToken.balanceOf(minter), balanceBefore, "borrower assets untouched");
        assertEq(loanToken.allowance(address(token), address(midnight)), 0, "approval spent");
        assertEq(midnight.withdrawable(id), units, "withdrawable");
    }

    function testPartialRepayThroughToken(uint256 repaid) public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndSettle(market);
        repaid = bound(repaid, 1, units - 1);
        _authorizeRepay();
        _repayThroughToken(market, repaid);
        assertEq(midnight.debt(id, minter), units - repaid, "remaining debt");
        assertEq(midnight.collateral(id, minter, 0), collateral - repaid, "remaining collateral");
        assertTrue(midnight.isHealthy(market, id, minter), "healthy");
    }

    function testRepayThroughTokenBelowPar(uint256 repaid) public {
        // Settled at 0.9 asset per token, repaying burns more tokens than the repaid units.
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrow(market, 600e18);
        _settle(900e18);
        repaid = bound(repaid, 1, units);
        _authorizeRepay();

        uint256 burned = repaid.mulDivUp(SUPPLY, 900e18);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemRepaid(id, minter, burned, repaid);
        _repayThroughToken(market, repaid);
        assertEq(midnight.debt(id, minter), units - repaid, "remaining debt");
        assertEq(midnight.collateral(id, minter, 0), collateral - burned, "remaining collateral");
        assertGe(token.previewRedeem(burned), repaid, "burned tokens cover the repaid units");
        assertLe(token.previewRedeem(burned) - repaid, 1, "rounding dust");
        assertEq(token.cash(), 900e18 - repaid, "cash");
    }

    function testOnRepayOnlyMidnight() public {
        Market memory market = _market();
        vm.expectRevert(IReceivableToken.NotMidnight.selector);
        token.onRepay(toId(market), market, 0, minter, abi.encode(uint256(0)));
    }

    function testOnRepayRequiresTokenAsCollateral() public {
        Market memory market = _market();
        market.collateralParams[0].token = address(otherToken);
        vm.expectRevert(IReceivableToken.InvalidRepayment.selector);
        _repayThroughToken(market, 0);
    }

    function testOnRepayRequiresAssetAsLoanToken() public {
        Market memory market = _market();
        market.loanToken = address(otherToken);
        vm.expectRevert(IReceivableToken.InvalidRepayment.selector);
        _repayThroughToken(market, 0);
    }

    function testOnRepayBeforeSettlement() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrow(market, 600e18);
        _authorizeRepay();
        deal(address(loanToken), address(token), units);
        vm.expectRevert(IReceivableToken.NotSettled.selector);
        _repayThroughToken(market, units);
        assertEq(midnight.debt(toId(market), minter), units, "debt unchanged");
    }

    function testOnRepaySettledAtZero() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrow(market, 600e18);
        _settle(0);
        _authorizeRepay();
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _repayThroughToken(market, units);
    }

    function testOnRepayMalformedData() public {
        Market memory market = _market();
        vm.prank(minter);
        vm.expectRevert();
        midnight.repay(market, 0, minter, address(token), "");
    }

    function testOnRepayRequiresAuthorization() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndSettle(market);
        vm.expectRevert(bytes4(keccak256("Unauthorized()")));
        _repayThroughToken(market, units);
    }

    function testOnRepayCannotSelectVictim() public {
        Market memory market = _market(LLTV);
        (uint256 units, uint256 collateral) = _borrowAndSettle(market, 300e18);
        _authorizeRepay();
        _mint(collateral);
        vm.prank(stranger);
        midnight.setIsAuthorized(minter, true, stranger);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, stranger);
        take(units, stranger, _buyOffer(market));
        vm.prank(stranger);
        midnight.setIsAuthorized(address(token), true, stranger);
        assertFalse(token.isWhitelisted(stranger), "borrower is not whitelisted");

        vm.prank(stranger);
        midnight.repay(market, units, stranger, address(token), abi.encode(uint256(0), minter));
        bytes32 id = toId(market);
        assertEq(midnight.debt(id, stranger), 0, "own debt repaid");
        assertEq(midnight.collateral(id, stranger, 0), collateral - units, "own collateral redeemed");
        assertEq(midnight.debt(id, minter), units, "victim debt unchanged");
        assertEq(midnight.collateral(id, minter, 0), collateral, "victim collateral unchanged");
    }

    function testOnRepayZeroUnits() public {
        Market memory market = _market();
        _settle(SUPPLY);
        _authorizeRepay();
        _repayThroughToken(market, 0);
        assertEq(token.cash(), SUPPLY, "no cash used");
    }

    /// LIQUIDATIONS ///

    /// @dev Supplies collateral and sells debt on a market with a liquidation incentive.
    function _borrow(Market memory market, uint256 units) internal returns (uint256, uint256 collateral) {
        collateral = units.mulDivUp(WAD, LLTV);
        _mint(collateral);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        take(units, minter, _buyOffer(market));
        return (units, collateral);
    }

    /// @dev Borrows, then settles every token at one unit of the asset.
    function _borrowAndSettle(Market memory market) internal returns (uint256 units, uint256 collateral) {
        return _borrowAndSettle(market, 600e18);
    }

    function _borrowAndSettle(Market memory market, uint256 units) internal returns (uint256, uint256 collateral) {
        (, collateral) = _borrow(market, units);
        _settle(SUPPLY);
        return (units, collateral);
    }

    function _liquidateThroughToken(Market memory market, uint256 repaidUnits) internal returns (uint256, uint256) {
        vm.prank(stranger);
        return midnight.liquidate(market, 0, 0, repaidUnits, minter, true, address(token), address(token), "");
    }

    function testPermissionlessLiquidationThroughToken() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndSettle(market);

        // A non-whitelisted liquidator with no capital liquidates after the incentive has fully ramped up.
        vm.warp(maturity + 1 hours);
        assertFalse(token.isWhitelisted(stranger), "liquidator not whitelisted");
        uint256 seized = units.mulDivDown(maxLif(LLTV, LIQUIDATION_CURSOR), WAD);
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(token), address(0), seized);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemSeized(stranger, id, minter, seized, seized, units);
        (uint256 seizedAssets, uint256 repaid) = _liquidateThroughToken(market, units);

        assertEq(seizedAssets, seized, "seized");
        assertEq(repaid, units, "repaid");
        assertEq(midnight.debt(id, minter), 0, "debt repaid");
        assertEq(midnight.collateral(id, minter, 0), collateral - seized, "collateral seized");
        assertEq(loanToken.balanceOf(stranger), seized - units, "liquidator profit");
        assertEq(token.balanceOf(address(token)), 0, "seized tokens burned");
        assertEq(token.balanceOf(stranger), 0, "liquidator holds no token");
        assertEq(token.totalSupply(), collateral - seized, "supply");
        assertEq(token.cash(), SUPPLY - seized, "cash backs the remaining supply and allowance");
        assertEq(loanToken.allowance(address(token), address(midnight)), 0, "allowance spent");
        assertEq(midnight.withdrawable(id), units, "lender can withdraw");
    }

    function testLiquidationThroughTokenBelowPar() public {
        // Settled at 0.98 asset per token, the liquidation incentive still covers the repaid units.
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrow(market, 600e18);
        _settle(980e18);
        vm.warp(maturity + 1 hours);

        uint256 seized = units.mulDivDown(maxLif(LLTV, LIQUIDATION_CURSOR), WAD);
        uint256 redeemed = seized.mulDivDown(980e18, SUPPLY);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemSeized(stranger, toId(market), minter, seized, redeemed, units);
        _liquidateThroughToken(market, units);
        assertEq(loanToken.balanceOf(stranger), redeemed - units, "liquidator profit");
        assertEq(midnight.debt(toId(market), minter), 0, "debt repaid");
    }

    function testLiquidationThroughTokenRevertsWhenSettlementBelowRepaidUnits() public {
        // Settled at 0.9 asset per token, the seized tokens redeem for less than the repaid units.
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrow(market, 600e18);
        _settle(900e18);
        vm.warp(maturity + 1 hours);

        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _liquidateThroughToken(market, units);
    }

    function testNonWhitelistedLiquidatorCannotKeepCollateral() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndSettle(market);
        vm.warp(maturity + 1 hours);

        deal(address(loanToken), liquidator, units);
        vm.prank(liquidator);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        midnight.liquidate(market, 0, 0, units, minter, true, liquidator, address(0), "");
    }

    function testOnLiquidateOnlyMidnight() public {
        Market memory market = _market(LLTV);
        vm.expectRevert(IReceivableToken.NotMidnight.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 0, 0, minter, address(token), "", 0);
    }

    function testOnLiquidateRequiresTokenAsReceiver() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndSettle(market);
        vm.warp(maturity + 1 hours);
        isWhitelisted[liquidator] = true;

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        midnight.liquidate(market, 0, 0, units, minter, true, liquidator, address(token), "");
    }

    function testOnLiquidateRequiresTokenAsCollateral() public {
        // The token holds stray tokens of its own, which a liquidation of another collateral must not burn.
        _mint(1e18);
        vm.prank(minter);
        token.transfer(address(token), 1e18);

        Market memory market = _market(LLTV);
        market.collateralParams[0].token = address(otherToken);
        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 1e18, 0, minter, address(token), "", 0);
    }

    function testOnLiquidateRequiresAssetAsLoanToken() public {
        Market memory market = _market(LLTV);
        market.loanToken = address(otherToken);
        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 0, 0, minter, address(token), "", 0);
    }

    function testOnLiquidateNeedsNoCapital(uint256 seizedAssets, uint256 elapsed) public {
        // Even when the incentive is close to 1, right after maturity, the seized tokens cover the repaid units.
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndSettle(market);
        seizedAssets = bound(seizedAssets, 1, units);
        elapsed = bound(elapsed, 1, 1 hours);
        vm.warp(maturity + elapsed);

        vm.prank(stranger);
        (uint256 seized, uint256 repaid) =
            midnight.liquidate(market, 0, seizedAssets, 0, minter, true, address(token), address(token), "");
        assertLe(repaid, seized, "repaid at most seized");
        assertEq(loanToken.balanceOf(stranger), seized - repaid, "liquidator profit");
    }

    function testOnLiquidateRevertsWhenOracleAbovePar() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndSettle(market);
        vm.warp(maturity + 1);
        oracle1.setPrice(2e36);

        // Above the incentive, the repaid units exceed the redeemed assets, so paying the liquidator underflows.
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _liquidateThroughToken(market, units);
    }

    function testOnLiquidateBeforeSettlement() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrow(market, 600e18);
        vm.warp(maturity + 1 hours);

        // The receivable has not been paid.
        vm.expectRevert(IReceivableToken.NotSettled.selector);
        _liquidateThroughToken(market, units);
    }

    function testMidnightAlwaysWhitelisted() public {
        Market memory market = _market();
        bytes32 id = toId(market);
        uint256 collateral = 100e18;

        _mint(collateral);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        assertEq(token.balanceOf(address(midnight)), collateral, "midnight balance");
        assertFalse(isWhitelisted[address(midnight)], "midnight not whitelisted by the issuer");

        vm.prank(minter);
        midnight.withdrawCollateral(market, 0, collateral, minter, minter);
        assertEq(midnight.collateral(id, minter, 0), 0, "collateral withdrawn");
        assertEq(token.balanceOf(minter), collateral, "borrower got the tokens back");
    }

    function testZeroValueLiquidationToAnyReceiver() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units,) = _borrow(market, 600e18);
        assertTrue(midnight.isHealthy(market, id, minter), "healthy at par");

        // The market's oracle marks the token down and the position becomes liquidatable before maturity.
        oracle1.setPrice(0.5e36);
        assertFalse(midnight.isHealthy(market, id, minter), "unhealthy after markdown");

        // A (0, 0) liquidation realizes the bad debt without seizing collateral.
        uint256 lossFactorBefore = midnight.lossFactor(id);
        assertFalse(token.isWhitelisted(stranger), "receiver not whitelisted");
        assertEq(stranger.code.length, 0, "receiver is EOA");
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(midnight), stranger, 0);
        vm.prank(liquidator);
        midnight.liquidate(market, 0, 0, 0, minter, false, stranger, address(0), "");
        assertLt(midnight.debt(id, minter), units, "bad debt realized");
        assertGt(midnight.lossFactor(id), lossFactorBefore, "loss factor increased");
    }

    /// MIDNIGHT FLOW ///

    function testBorrowOnMidnightAndLiquidateAfterMaturity() public {
        Market memory market = _market();
        bytes32 id = toId(market);
        uint256 units = 600e18;

        // The minter mints receivable tokens, pledges them and sells debt.
        _mint(units);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, units, minter);
        (, uint256 sellerAssets) = take(units, minter, _buyOffer(market));
        assertEq(midnight.debt(id, minter), units, "debt");
        assertEq(sellerAssets, units.mulDivDown(TickLib.tickToPrice(TICK), WAD), "proceeds");
        assertEq(loanToken.balanceOf(minter), sellerAssets, "minter balance");

        // The receivable is paid in full, backing the collateral.
        _settle(SUPPLY);
        assertEq(token.cash(), SUPPLY, "cash");

        // After maturity, a whitelisted liquidator repays the debt, seizes the collateral and redeems it.
        vm.warp(maturity + 1);
        isWhitelisted[liquidator] = true;
        deal(address(loanToken), liquidator, units);
        vm.prank(liquidator);
        (uint256 seized, uint256 repaid) =
            midnight.liquidate(market, 0, 0, units, minter, true, liquidator, address(0), "");
        assertEq(repaid, units, "repaid");
        assertEq(seized, units, "seized");
        assertEq(midnight.debt(id, minter), 0, "debt repaid");

        vm.prank(liquidator);
        token.redeem(seized, liquidator);
        assertEq(loanToken.balanceOf(liquidator), units, "liquidator cash");
        assertEq(midnight.withdrawable(id), units, "lender can withdraw");

        // The minter collects the share of the receivable it did not borrow against.
        vm.prank(minter);
        assertEq(token.mintAndRedeem(SUPPLY - units, minter), SUPPLY - units, "unused allowance");
        assertEq(token.cash(), 0, "cash");
    }
}
