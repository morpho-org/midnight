// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {IMorpho, MarketParams} from "../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {IMidnight, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {ISellCallback} from "../src/interfaces/ICallbacks.sol";
import {CALLBACK_SUCCESS, ORACLE_PRICE_SCALE} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK} from "../src/libraries/TickLib.sol";
import {BlueSwapAndTake} from "../src/periphery/blue-swap-and-take/BlueSwapAndTake.sol";
import {ISwapper} from "../src/periphery/blue-swap-and-take/interfaces/ISwapper.sol";
import {ERC20Lib} from "../src/periphery/libraries/ERC20Lib.sol";
import {IEcrecoverRatifier} from "../src/ratifiers/interfaces/IEcrecoverRatifier.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {BaseTest, LLTV, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {ERC20} from "./erc20s/ERC20.sol";
import {ERC20USDT} from "./erc20s/ERC20USDT.sol";
import {GenericSwapper} from "./helpers/GenericSwapper.sol";
import {MockExchange} from "./helpers/MockExchange.sol";

contract BlueSwapAndTakeTest is BaseTest {
    IMorpho internal blue;
    BlueSwapAndTake internal swapAndTake;
    GenericSwapper internal swapper;
    MockExchange internal exchange;
    ERC20 internal usdc;
    ERC20USDT internal usdt;
    MarketParams internal blueMarket;
    Offer internal offer;
    bytes internal proof;
    bytes internal route;

    function setUp() public override {
        super.setUp();
        blue = IMorpho(deployCode("Morpho.sol", abi.encode(address(this))));
        blue.enableIrm(address(0));
        blue.enableLltv(LLTV);
        usdc = new ERC20("USD Coin", "USDC");
        usdt = new ERC20USDT("USDT");
        blueMarket = MarketParams(address(usdc), address(collateralToken1), address(oracle1), address(0), LLTV);
        blue.createMarket(blueMarket);
        swapAndTake = new BlueSwapAndTake(midnight, blue, address(ecrecoverRatifier));
        swapper = new GenericSwapper();
        exchange = new MockExchange();
        exchange.setRate(ORACLE_PRICE_SCALE);
        deal(address(usdt), address(exchange), 100e6);
        route = abi.encode(
            address(exchange), abi.encodeCall(exchange.swap, (address(usdc), address(usdt), 50e6)), borrower
        );

        deal(address(usdc), lender, 100e6);
        vm.startPrank(lender);
        usdc.approve(address(blue), 100e6);
        blue.supply(blueMarket, 100e6, 0, lender, hex"");
        blue.setAuthorization(address(swapAndTake), true);
        usdt.approve(address(midnight), 100e6);
        vm.stopPrank();
        vm.prank(borrower);
        midnight.setIsAuthorized(address(swapAndTake), true, borrower);

        offer.market.midnight = address(midnight);
        offer.market.chainId = block.chainid;
        offer.market.loanToken = address(usdt);
        offer.market.maturity = block.timestamp + 1 days;
        offer.market.collateralParams
            .push(CollateralParams(address(collateralToken1), LLTV, LIQUIDATION_CURSOR, address(oracle1)));
        offer.buy = true;
        offer.maker = lender;
        offer.ratifier = address(ecrecoverRatifier);
        offer.expiry = block.timestamp + 1 days;
        offer.tick = MAX_TICK / 2; // The buyer pays 50 USDT for 100 units.
        offer.maxUnits = 200e6;
        offer.callbackData = abi.encode(swapAndTake, blueMarket, ORACLE_PRICE_SCALE);
        bytes32 root = HashLib.hashOffer(offer);
        proof =
            abi.encode(signature(root, privateKey[lender], address(ecrecoverRatifier), 0), root, 0, new bytes32[](0));
        collateralize(offer.market, borrower, 100e6);
    }

    function testBorrowAndRepayUsdtWithLenderUsdcOnBlue() public {
        vm.prank(borrower);
        (uint256 buyerAssets, uint256 sellerAssets) =
            swapAndTake.fill(offer, proof, 100e6, swapper, route, borrower, address(0), hex"");
        assertEq(buyerAssets, 50e6);
        assertEq(sellerAssets, 50e6);
        assertEq(usdc.balanceOf(address(blue)), 50e6);
        assertEq(usdc.balanceOf(address(exchange)), 50e6);
        assertEq(usdt.balanceOf(borrower), 50e6);
        assertEq(usdt.balanceOf(lender), 0);
        bytes32 id = toId(offer.market);
        assertEq(midnight.credit(id, lender), 100e6);
        assertEq(midnight.debt(id, borrower), 100e6);

        deal(address(usdt), borrower, 100e6);
        vm.startPrank(borrower);
        usdt.approve(address(midnight), 100e6);
        midnight.repay(offer.market, 100e6, borrower, address(0), hex"");
        vm.stopPrank();
        vm.prank(lender);
        midnight.withdraw(offer.market, 100e6, lender, lender);
        assertEq(midnight.debt(id, borrower), 0);
        assertEq(usdt.balanceOf(lender), 100e6);
    }

    function testBuyerAssetsMatchWithSettlementFeeAndRounding() public {
        uint256 units = 100e6 + 1;
        collateralize(offer.market, borrower, units);
        midnight.setMarketSettlementFee(toId(offer.market), 1, 1e12);

        vm.prank(borrower);
        (uint256 buyerAssets, uint256 sellerAssets) =
            swapAndTake.fill(offer, proof, units, swapper, route, borrower, address(0), hex"");

        assertEq(buyerAssets, 50e6);
        assertEq(sellerAssets, 49_999_900);
        assertEq(midnight.claimableSettlementFee(address(usdt)), buyerAssets - sellerAssets);
        assertEq(usdt.balanceOf(lender), 0);
    }

    function testBuyerAssetsMismatchRevertsFunding() public {
        vm.mockCall(
            address(midnight),
            abi.encodeCall(IMidnight.take, (offer, proof, 100e6, borrower, borrower, address(0), hex"")),
            abi.encode(uint256(50e6 + 1), uint256(50e6))
        );

        vm.expectRevert(abi.encodeWithSelector(BlueSwapAndTake.BuyerAssetsMismatch.selector, 50e6, 50e6 + 1));
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, swapper, route, borrower, address(0), hex"");

        assertEq(usdc.balanceOf(address(blue)), 100e6);
        assertEq(usdc.balanceOf(address(exchange)), 0);
        assertEq(usdt.balanceOf(address(exchange)), 100e6);
        assertEq(usdt.balanceOf(lender), 0);
    }

    function testForwardsSellerCallbackAndReceiver() public {
        address sellerCallback = makeAddr("sellerCallback");
        bytes32 id = toId(offer.market);
        bytes memory callData = abi.encodeCall(
            ISellCallback.onSell, (id, offer.market, 50e6, 100e6, 0, borrower, otherBorrower, hex"1234")
        );
        vm.mockCall(sellerCallback, callData, abi.encode(CALLBACK_SUCCESS));
        vm.expectCall(sellerCallback, callData);
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, swapper, route, otherBorrower, sellerCallback, hex"1234");
        assertEq(usdt.balanceOf(otherBorrower), 50e6);
        assertEq(midnight.debt(id, borrower), 100e6);
    }

    function testBorrowerMustAuthorizeSwapAndTake() public {
        vm.startPrank(borrower);
        midnight.setIsAuthorized(address(swapAndTake), false, borrower);
        vm.expectRevert(IMidnight.TakerUnauthorized.selector);
        swapAndTake.fill(offer, proof, 100e6, swapper, route, borrower, address(0), hex"");
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(blue)), 100e6);
        assertEq(usdt.balanceOf(address(exchange)), 100e6);
        assertEq(midnight.debt(toId(offer.market), borrower), 0);
    }

    function testChangedBluePriceInvalidatesSignature() public {
        offer.callbackData = abi.encode(swapAndTake, blueMarket, ORACLE_PRICE_SCALE / 2);
        vm.expectRevert(IEcrecoverRatifier.InvalidProof.selector);
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, swapper, route, borrower, address(0), hex"");
        assertEq(usdc.balanceOf(address(blue)), 100e6);
    }

    function testEmptySwapCannotUseExistingBalances() public {
        deal(address(usdt), address(swapAndTake), 50e6);
        deal(address(usdt), lender, 50e6);
        vm.mockCall(address(swapper), abi.encodePacked(ISwapper.onSwap.selector), abi.encode(CALLBACK_SUCCESS));
        vm.expectRevert(BlueSwapAndTake.InsufficientOutput.selector);
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, swapper, route, borrower, address(0), hex"");
        assertEq(usdc.balanceOf(address(blue)), 100e6);
    }

    function testFundedMakerCanStillBeFilledDirectly() public {
        deal(address(usdt), lender, 50e6);
        vm.prank(borrower);
        midnight.take(offer, proof, 100e6, borrower, borrower, address(0), hex"");
        assertEq(usdc.balanceOf(address(blue)), 100e6);
        assertEq(usdt.balanceOf(borrower), 50e6);
        assertEq(midnight.debt(toId(offer.market), borrower), 100e6);
    }

    function testZeroSwapperFillsQuotedSameTokenAmount() public {
        offer.market.loanToken = address(usdc);
        bytes32 root = HashLib.hashOffer(offer);
        proof =
            abi.encode(signature(root, privateKey[lender], address(ecrecoverRatifier), 0), root, 0, new bytes32[](0));
        bytes32 id = toId(offer.market);
        uint256 bound = swapAndTake.buyerAssetsBound(id, offer.market, lender, offer.callbackData);
        assertEq(bound, 100e6);
        collateralize(offer.market, borrower, 2 * bound);
        vm.prank(lender);
        usdc.approve(address(midnight), bound);
        vm.prank(borrower);
        (uint256 buyerAssets,) =
            swapAndTake.fill(offer, proof, 2 * bound, ISwapper(address(0)), hex"", borrower, address(0), hex"");
        assertEq(buyerAssets, bound);
        assertEq(usdc.balanceOf(borrower), bound);
        assertEq(midnight.debt(id, borrower), 2 * bound);
        assertEq(swapAndTake.buyerAssetsBound(id, offer.market, lender, offer.callbackData), 0);
    }

    function testZeroSwapperRejectsDifferentTokens() public {
        vm.expectRevert(BlueSwapAndTake.InvalidSwap.selector);
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, ISwapper(address(0)), hex"", borrower, address(0), hex"");
    }

    function testZeroSwapperRejectsNonParPrice() public {
        offer.market.loanToken = address(usdc);
        offer.callbackData = abi.encode(swapAndTake, blueMarket, 2 * ORACLE_PRICE_SCALE);
        bytes32 root = HashLib.hashOffer(offer);
        proof =
            abi.encode(signature(root, privateKey[lender], address(ecrecoverRatifier), 0), root, 0, new bytes32[](0));
        vm.expectRevert(BlueSwapAndTake.InvalidSwap.selector);
        vm.prank(borrower);
        swapAndTake.fill(offer, proof, 100e6, ISwapper(address(0)), hex"", borrower, address(0), hex"");
    }

    function testBoundUsesLenderSharesLiquidityAndBlueBalance() public {
        offer.callbackData = abi.encode(swapAndTake, blueMarket, 3 * ORACLE_PRICE_SCALE / 2);
        bytes32 id = toId(offer.market);
        assertEq(swapAndTake.buyerAssetsBound(id, offer.market, otherLender, offer.callbackData), 0);
        assertEq(swapAndTake.buyerAssetsBound(id, offer.market, lender, offer.callbackData), 150e6);

        deal(address(collateralToken1), address(this), 100e6);
        ERC20Lib.safeApprove(address(collateralToken1), address(blue), 100e6);
        blue.supplyCollateral(blueMarket, 100e6, address(this), hex"");
        // Leave the borrowed tokens at Blue so the market liquidity is lower than Blue's token balance.
        blue.borrow(blueMarket, 60e6, 0, address(this), address(blue));
        assertEq(swapAndTake.buyerAssetsBound(id, offer.market, lender, offer.callbackData), 60e6);

        deal(address(usdc), address(blue), 3);
        assertEq(swapAndTake.buyerAssetsBound(id, offer.market, lender, offer.callbackData), 4);
    }
}
