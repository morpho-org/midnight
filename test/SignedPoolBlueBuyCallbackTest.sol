// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {IMorpho, MarketParams} from "../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {BaseTest, LLTV, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {ERC20USDT} from "./erc20s/ERC20USDT.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {ORACLE_PRICE_SCALE} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK} from "../src/libraries/TickLib.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {IEcrecoverRatifier, Signature} from "../src/ratifiers/interfaces/IEcrecoverRatifier.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {SignedPoolBlueBuyCallback} from "../src/periphery/signed-pool-blue-buy-callback/SignedPoolBlueBuyCallback.sol";
import {
    ISwapRouter02,
    UniswapV3PoolSwapper
} from "../src/periphery/signed-pool-blue-buy-callback/UniswapV3PoolSwapper.sol";

contract MockSwapRouter02 is ISwapRouter02 {
    error AboveMaximumInput();

    mapping(uint24 => uint256) public price;
    bool public shortOutput;

    function setPrice(uint24 fee, uint256 newPrice) external {
        price[fee] = newPrice;
    }

    function setShortOutput() external {
        shortOutput = true;
    }

    function exactOutputSingle(ExactOutputSingleParams calldata params) external payable returns (uint256 amountIn) {
        amountIn = params.amountOut * price[params.fee] / 1e6;
        require(amountIn <= params.amountInMaximum, AboveMaximumInput());
        SafeTransferLib.safeTransferFrom(params.tokenIn, msg.sender, address(this), amountIn);
        SafeTransferLib.safeTransfer(params.tokenOut, params.recipient, params.amountOut - (shortOutput ? 1 : 0));
    }
}

contract SignedPoolBlueBuyCallbackTest is BaseTest {
    uint128 internal constant CAP = 100e6;
    uint24 internal constant FEE_A = 100;
    uint24 internal constant FEE_B = 500;

    IMorpho internal blue;
    MarketParams internal blueMarket;
    SignedPoolBlueBuyCallback internal callback;
    MockSwapRouter02 internal swapRouter;
    UniswapV3PoolSwapper internal poolA;
    UniswapV3PoolSwapper internal poolB;
    ERC20USDT internal sourceToken;
    Market internal market;

    function setUp() public override {
        super.setUp();
        sourceToken = new ERC20USDT("source");
        blue = IMorpho(deployCode("Morpho.sol", abi.encode(address(this))));
        blue.enableIrm(address(0));
        blue.enableLltv(LLTV);
        blueMarket = MarketParams(address(sourceToken), address(collateralToken1), address(oracle1), address(0), LLTV);
        blue.createMarket(blueMarket);

        callback = new SignedPoolBlueBuyCallback(lender, address(midnight), address(blue));
        deal(address(sourceToken), address(this), 2 * CAP);
        sourceToken.approve(address(blue), 2 * CAP);
        blue.supply(blueMarket, 2 * CAP, 0, address(callback), hex"");

        swapRouter = new MockSwapRouter02();
        poolA = new UniswapV3PoolSwapper(swapRouter, FEE_A);
        poolB = new UniswapV3PoolSwapper(swapRouter, FEE_B);
        swapRouter.setPrice(FEE_A, 0.99e6);
        swapRouter.setPrice(FEE_B, 1e6);
        deal(address(loanToken), address(swapRouter), 2 * CAP);

        market.chainId = block.chainid;
        market.midnight = address(midnight);
        market.loanToken = address(loanToken);
        market.maturity = block.timestamp + 100;
        market.collateralParams
            .push(CollateralParams(address(collateralToken1), LLTV, LIQUIDATION_CURSOR, address(oracle1)));
        midnight.setMarketTickSpacing(midnight.touchMarket(market), 1);
        collateralize(market, borrower, 2 * CAP);
    }

    function testSignedVariantsSharePositionAndOfferCap() public {
        (Offer memory offerA, Offer memory offerB, bytes memory proofA, bytes memory proofB) = _signedVariants();
        assertEq(callback.buyerAssetsBound(bytes32(0), market, lender, offerA.callbackData), 2 * CAP);

        _take(offerA, proofA, 60e6);
        _take(offerB, proofB, 40e6);

        bytes32 id = midnight.touchMarket(market);
        assertEq(midnight.debt(id, borrower), CAP);
        assertEq(midnight.credit(id, lender), CAP);
        assertEq(midnight.consumed(lender, offerA.group), CAP);
        assertEq(loanToken.balanceOf(borrower), CAP);
        assertEq(sourceToken.balanceOf(lender), 0.6e6);
        assertEq(sourceToken.balanceOf(address(blue)), CAP);
        assertEq(sourceToken.balanceOf(address(swapRouter)), 99.4e6);
        assertEq(sourceToken.balanceOf(address(callback)), 0);
        assertEq(sourceToken.allowance(address(callback), address(poolA)), 0);
        assertEq(sourceToken.allowance(address(poolA), address(swapRouter)), 0);
        assertEq(sourceToken.allowance(address(callback), address(poolB)), 0);
        assertEq(sourceToken.allowance(address(poolB), address(swapRouter)), 0);
        assertEq(loanToken.allowance(address(callback), address(midnight)), 0);

        vm.expectRevert(IMidnight.ConsumedUnits.selector);
        _take(offerB, proofB, 1e6);
    }

    function testChangingSignedPoolInvalidatesProof() public {
        (Offer memory offerA,, bytes memory proofA,) = _signedVariants();
        offerA.callbackData = abi.encode(blueMarket, ORACLE_PRICE_SCALE, address(poolB));

        vm.expectRevert(IEcrecoverRatifier.InvalidProof.selector);
        _take(offerA, proofA, 10e6);
    }

    function testRevertsAboveSignedFxBudget() public {
        (Offer memory offerA,, bytes memory proofA,) = _signedVariants();
        swapRouter.setPrice(FEE_A, 1.01e6);

        vm.expectRevert(MockSwapRouter02.AboveMaximumInput.selector);
        _take(offerA, proofA, 10e6);
        assertEq(sourceToken.balanceOf(address(blue)), 2 * CAP);
        assertEq(midnight.consumed(lender, offerA.group), 0);
    }

    function testShortSwapCannotUseExistingLoanTokens() public {
        (Offer memory offerA,, bytes memory proofA,) = _signedVariants();
        deal(address(loanToken), address(callback), 1e6);
        swapRouter.setShortOutput();

        vm.expectRevert(SignedPoolBlueBuyCallback.InsufficientOutput.selector);
        _take(offerA, proofA, 10e6);
        assertEq(loanToken.balanceOf(address(callback)), 1e6);
        assertEq(sourceToken.balanceOf(address(blue)), 2 * CAP);
        assertEq(midnight.consumed(lender, offerA.group), 0);
    }

    function testSamePositionFundsSameTokenOffer() public {
        Offer memory offer = _offer(address(0));
        offer.market.loanToken = address(sourceToken);
        midnight.setMarketTickSpacing(midnight.touchMarket(offer.market), 1);
        collateralize(offer.market, borrower, CAP);
        bytes32 root = HashLib.hashOffer(offer);
        Signature memory sig = signature(root, privateKey[lender], address(ecrecoverRatifier), 0);

        _take(offer, abi.encode(sig, root, 0, new bytes32[](0)), CAP);

        assertEq(sourceToken.balanceOf(borrower), CAP);
        assertEq(sourceToken.balanceOf(address(blue)), CAP);
    }

    function _offer(address swapper) internal view returns (Offer memory offer) {
        offer.market = market;
        offer.buy = true;
        offer.maker = lender;
        offer.expiry = block.timestamp + 100;
        offer.tick = MAX_TICK;
        offer.callback = address(callback);
        offer.callbackData = abi.encode(blueMarket, ORACLE_PRICE_SCALE, swapper);
        offer.ratifier = address(ecrecoverRatifier);
        offer.maxUnits = CAP;
    }

    function _signedVariants()
        internal
        view
        returns (Offer memory offerA, Offer memory offerB, bytes memory proofA, bytes memory proofB)
    {
        offerA = _offer(address(poolA));
        offerB = _offer(address(poolB));
        bytes32 leafA = HashLib.hashOffer(offerA);
        bytes32 leafB = HashLib.hashOffer(offerB);
        bytes32 root = HashLib.hashNode(leafA, leafB);
        Signature memory sig = signature(root, privateKey[lender], address(ecrecoverRatifier), 1);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leafB;
        proofA = abi.encode(sig, root, 0, proof);
        proof[0] = leafA;
        proofB = abi.encode(sig, root, 1, proof);
    }

    function _take(Offer memory offer, bytes memory proof, uint256 units) internal {
        vm.prank(borrower);
        midnight.take(offer, proof, units, borrower, borrower, address(0), hex"");
    }
}
