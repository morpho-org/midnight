// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../lib/forge-std/src/Test.sol";
import {ERC20} from "./erc20s/ERC20.sol";
import {Offer} from "../src/interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS} from "../src/libraries/ConstantsLib.sol";
import {BaseSwapper} from "../src/periphery/blue-swap-buy-callback/swappers/BaseSwapper.sol";
import {CurveSwapper} from "../src/periphery/blue-swap-buy-callback/swappers/CurveSwapper.sol";
import {ZeroExSwapper} from "../src/periphery/blue-swap-buy-callback/swappers/ZeroExSwapper.sol";
import {
    UniswapV3Swapper,
    IUniswapV3SwapRouter
} from "../src/periphery/blue-swap-buy-callback/swappers/UniswapV3Swapper.sol";
import {BlueSwapBuyCallbackBase} from "./BlueSwapBuyCallbackTest.sol";
import {ERC20USDT} from "./erc20s/ERC20USDT.sol";

contract MockSwapVenue is Test {
    ERC20 internal tokenIn;
    ERC20 internal tokenOut;

    constructor(ERC20 input, ERC20 output) {
        tokenIn = input;
        tokenOut = output;
    }

    function coins(uint256 index) external view returns (address) {
        if (index == 1) return address(tokenIn);
        if (index == 2) return address(tokenOut);
        revert();
    }

    function sellEntireBalance() external {
        uint256 amount = tokenIn.balanceOf(msg.sender);
        assertEq(tokenIn.allowance(msg.sender, address(this)), amount);
        tokenIn.transferFrom(msg.sender, address(this), amount);
        tokenOut.transfer(msg.sender, amount * 1e12 + 1);
    }

    // Like 3pool, return no data. Deliberately ignore the floor to exercise the swapper's own check.
    function exchange(int128 i, int128 j, uint256 dx, uint256 minDy) external {
        assertEq(i, 1);
        assertEq(j, 2);
        assertEq(minDy, dx * 1e12);
        tokenIn.transferFrom(msg.sender, address(this), dx);
        tokenOut.transfer(msg.sender, dx * 1e12 + 1);
    }

    function exactInputSingle(IUniswapV3SwapRouter.ExactInputSingleParams calldata p) external returns (uint256) {
        assertEq(p.tokenOut, address(tokenOut));
        assertEq(p.recipient, msg.sender);
        assertEq(p.fee, 100);
        assertEq(p.sqrtPriceLimitX96, 0);
        assertGe(p.deadline, block.timestamp);
        assertEq(p.amountOutMinimum, p.amountIn * 1e12);
        // Model a partial spend and a router that overstates output.
        ERC20USDT(p.tokenIn).transferFrom(msg.sender, address(this), p.amountIn - 1);
        uint256 output = p.amountIn * 1e12 + 1;
        tokenOut.transfer(msg.sender, output);
        return output + 1;
    }
}

contract SwappersTest is BlueSwapBuyCallbackBase {
    MockSwapVenue internal venue;

    function setUp() public override {
        super.setUp();
        venue = new MockSwapVenue(tokenIn, tokenOut);
    }

    function testCurvePartialTakes() public {
        checkTakes(new CurveSwapper(), abi.encode(address(venue), 1, 2, otherLender), 0, 7);
    }

    function testUniswapPartialTakes() public {
        checkTakes(new UniswapV3Swapper(address(venue)), abi.encode(100, otherLender), 1, 7);
    }

    function testZeroExPartialTakes() public {
        ZeroExSwapper adapter = new ZeroExSwapper(address(venue));
        bytes memory payload = abi.encodePacked(venue.sellEntireBalance.selector, hex"01020304");
        vm.expectCall(address(venue), payload, 2);
        checkTakes(adapter, abi.encode(payload, otherLender), 0, 0);
    }

    function testZeroExShortfallRevertsSwap() public {
        ZeroExSwapper adapter = new ZeroExSwapper(address(venue));
        deal(address(tokenIn), address(adapter), 1e6);
        deal(address(tokenOut), address(venue), 1e18 + 1);
        deal(address(tokenOut), address(adapter), 1);
        bytes memory route = abi.encode(abi.encodeCall(venue.sellEntireBalance, ()), otherLender);

        vm.expectRevert(BaseSwapper.InsufficientOutput.selector);
        adapter.onSwap(address(tokenIn), address(tokenOut), 1e6, 1e18 + 2, route);
        assertEq(tokenIn.balanceOf(address(adapter)), 1e6);
        assertEq(tokenOut.balanceOf(address(adapter)), 1);
        assertEq(tokenIn.allowance(address(adapter), address(venue)), 0);
    }

    function checkTakes(BaseSwapper adapter, bytes memory route, uint256 refund, uint256 initialInput) internal {
        supply(1e6);
        collateralize(market, borrower, 1e18);
        (Offer memory offer, bytes memory proof) = signedOffer(1e18);
        offer.callbackData = abi.encode(abi.encode(params, price), abi.encode(adapter, route));
        deal(address(tokenOut), address(venue), 1e18 + 2);
        deal(address(tokenIn), address(adapter), initialInput);
        deal(address(tokenOut), address(adapter), 9);

        for (uint256 i; i < 2; i++) {
            uint256 units = i == 0 ? 6e17 : 4e17;
            vm.prank(borrower);
            (uint256 buyerAssets,) = midnight.take(offer, proof, units, borrower, borrower, address(0), hex"");
            assertEq(buyerAssets, units);
            assertEq(tokenIn.allowance(address(adapter), address(venue)), 0);
            assertEq(tokenIn.balanceOf(address(adapter)), initialInput);
            assertEq(tokenOut.balanceOf(address(adapter)), 9);
            assertEq(tokenOut.balanceOf(address(callback)), 0);
            assertEq(tokenOut.balanceOf(otherLender), i + 1);
            assertEq(tokenIn.balanceOf(otherLender), refund * (i + 1));
        }
    }

    function testUniswapRepeatedUsdtInput() public {
        ERC20USDT usdt = new ERC20USDT("USDT");
        UniswapV3Swapper adapter = new UniswapV3Swapper(address(venue));
        deal(address(tokenOut), address(venue), 2e18 + 2);
        for (uint256 i; i < 2; i++) {
            deal(address(usdt), address(adapter), 1e6);
            assertEq(
                adapter.onSwap(address(usdt), address(tokenOut), 1e6, 1e18, abi.encode(100, otherLender)),
                CALLBACK_SUCCESS
            );
            assertEq(usdt.allowance(address(adapter), address(venue)), 0);
        }
        assertEq(usdt.balanceOf(otherLender), 2);
    }

    function testCurveWrongIndices() public {
        CurveSwapper adapter = new CurveSwapper();
        deal(address(tokenIn), address(adapter), 1e6);
        vm.expectRevert(CurveSwapper.InvalidCoins.selector);
        adapter.onSwap(address(tokenIn), address(tokenOut), 1e6, 1e18, abi.encode(address(venue), 2, 1, borrower));
    }

    function testInsufficientFreshOutput() public {
        CurveSwapper adapter = new CurveSwapper();
        deal(address(tokenIn), address(adapter), 1e6);
        deal(address(tokenOut), address(adapter), 1);
        vm.mockCall(address(venue), abi.encodeWithSelector(venue.exchange.selector), hex"");
        vm.expectRevert(BaseSwapper.InsufficientOutput.selector);
        adapter.onSwap(address(tokenIn), address(tokenOut), 1e6, 1, abi.encode(address(venue), 1, 2, borrower));
    }
}
