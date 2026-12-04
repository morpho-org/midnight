// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../lib/forge-std/src/Test.sol";
import {ERC20} from "./erc20s/ERC20.sol";
import {IERC20} from "../src/periphery/receivable-token/interfaces/IERC20.sol";
import {IReceivableQueue, Signature} from "../src/periphery/receivable-token/interfaces/IReceivableQueue.sol";
import {IReceivableQueueFactory} from "../src/periphery/receivable-token/interfaces/IReceivableQueueFactory.sol";
import {IReceivableToken} from "../src/periphery/receivable-token/interfaces/IReceivableToken.sol";

contract ReceivableQueueTest is Test {
    uint64 internal constant SETTLEMENT_DATE = 1_800_000_000;
    bytes32 internal constant SETTLEMENT_TYPEHASH =
        keccak256("Settlement(uint256 nonce,int256 amount,uint64 settlementDate)");
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(uint256 chainId,address verifyingContract)");

    address internal midnight = makeAddr("midnight");
    address internal acquirer = makeAddr("acquirer");
    address internal payer = makeAddr("payer");
    address internal whitelister = makeAddr("whitelister");
    address internal stranger = makeAddr("stranger");
    address internal signer;
    uint256 internal signerKey;
    ERC20 internal asset;
    IReceivableQueueFactory internal factory;
    IReceivableQueue internal queue;

    function setUp() public {
        (signer, signerKey) = makeAddrAndKey("signer");
        asset = new ERC20("Asset", "ASSET");
        vm.mockCall(address(asset), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(6)));

        vm.expectEmit();
        emit IReceivableQueueFactory.Constructor(midnight, address(this));
        factory = IReceivableQueueFactory(deployCode("ReceivableQueueFactory.sol", abi.encode(midnight)));
        queue = IReceivableQueue(factory.createQueue(acquirer, address(asset), signer, whitelister, "Receivable", "R"));
        deal(address(asset), payer, type(uint128).max);
    }

    function _sign(uint256 key, address verifyingQueue, uint256 chainId, uint256 nonce, int256 amount, uint64 date)
        internal
        pure
        returns (Signature memory)
    {
        bytes32 structHash = keccak256(abi.encode(SETTLEMENT_TYPEHASH, nonce, amount, date));
        bytes32 separator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, chainId, verifyingQueue));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, keccak256(bytes.concat("\x19\x01", separator, structHash)));
        return Signature({v: v, r: r, s: s});
    }

    function _signature(uint256 nonce, int256 amount, uint64 date) internal view returns (Signature memory) {
        return _sign(signerKey, address(queue), block.chainid, nonce, amount, date);
    }

    function _push(int256 amount) internal returns (address) {
        uint256 nonce = queue.nextNonce();
        return queue.pushSettlement(nonce, amount, SETTLEMENT_DATE, _signature(nonce, amount, SETTLEMENT_DATE));
    }

    function _pay(uint256 amount) internal {
        vm.prank(payer);
        assertTrue(asset.transfer(address(queue), amount));
    }

    function testCreateQueue() public {
        address predicted =
            factory.computeQueueAddress(stranger, address(asset), signer, whitelister, "Receivable", "R");
        assertFalse(factory.isQueue(predicted));
        assertNotEq(predicted, address(queue), "acquirer");
        assertNotEq(
            predicted,
            factory.computeQueueAddress(stranger, address(asset), payer, whitelister, "Receivable", "R"),
            "signer"
        );
        assertNotEq(
            predicted,
            factory.computeQueueAddress(stranger, address(asset), signer, payer, "Receivable", "R"),
            "whitelister"
        );
        assertNotEq(
            predicted, factory.computeQueueAddress(stranger, payer, signer, whitelister, "Receivable", "R"), "asset"
        );
        assertNotEq(
            predicted, factory.computeQueueAddress(stranger, address(asset), signer, whitelister, "R", "R"), "name"
        );
        assertNotEq(
            predicted,
            factory.computeQueueAddress(stranger, address(asset), signer, whitelister, "Receivable", "Receivable"),
            "symbol"
        );

        vm.expectEmit(address(factory));
        emit IReceivableQueueFactory.CreateQueue(
            predicted, stranger, address(asset), signer, whitelister, "Receivable", "R", payer
        );
        vm.prank(payer);
        address created = factory.createQueue(stranger, address(asset), signer, whitelister, "Receivable", "R");
        assertEq(created, predicted);
        assertTrue(factory.isQueue(created));
        assertEq(IReceivableQueue(created).factory(), address(factory));
        assertEq(IReceivableQueue(created).midnight(), midnight);
    }

    function testRegisterTokenOnlyQueue() public {
        address predicted = queue.computeTokenAddress(0);
        assertFalse(factory.isReceivableToken(predicted));
        vm.prank(stranger);
        vm.expectRevert(IReceivableQueueFactory.NotQueue.selector);
        factory.registerToken(predicted);

        assertEq(_push(100), predicted);
        assertTrue(factory.isReceivableToken(predicted));
        assertFalse(factory.isReceivableToken(address(queue)));
    }

    function testPushSettlementByStranger() public {
        uint64 date = SETTLEMENT_DATE;
        address predicted = queue.computeTokenAddress(0);
        Signature memory sig = _signature(0, 100, date);
        assertEq(predicted.code.length, 0);

        vm.expectEmit(address(queue));
        emit IReceivableQueue.PushSettlement(0, 100, date, predicted, 100, 0, stranger);
        vm.prank(stranger);
        address created = queue.pushSettlement(0, 100, date, sig);
        assertEq(created, predicted);
        assertEq(queue.nextNonce(), 1);
        assertEq(queue.length(), 1);
        assertEq(queue.tokenAt(0), created);
        assertEq(queue.borrowPower(created), 100);
        assertEq(queue.paid(created), 0);
        assertEq(queue.outstanding(), 100);
        assertEq(IReceivableToken(created).settlementDate(), date);
        (uint256 pendingBorrowPower, uint64 pendingDate, uint256 pendingNonce) = queue.pendingToken();
        assertEq(pendingBorrowPower, 0);
        assertEq(pendingDate, 0);
        assertEq(pendingNonce, 0);
    }

    function testPushSettlementInvalidSignature() public {
        uint64 date = SETTLEMENT_DATE;
        Signature memory sig = _signature(0, 100, date);
        Signature memory wrongKey = _sign(uint256(1), address(queue), block.chainid, 0, 100, date);
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.pushSettlement(0, 100, date, wrongKey);

        Signature memory invalidV = Signature({v: 0, r: sig.r, s: sig.s});
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.pushSettlement(0, 100, date, invalidV);

        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.pushSettlement(0, -100, date, sig);
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.pushSettlement(0, 100, date + 1, sig);

        IReceivableQueue otherQueue =
            IReceivableQueue(factory.createQueue(stranger, address(asset), signer, whitelister, "Receivable", "R"));
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        otherQueue.pushSettlement(0, 100, date, sig);
        assertEq(otherQueue.nextNonce(), 0);

        Signature memory wrongChain = _sign(signerKey, address(queue), block.chainid + 1, 0, 100, date);
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.pushSettlement(0, 100, date, wrongChain);
        assertEq(queue.nextNonce(), 0);
    }

    function testPushSettlementOutOfOrderSkippedAndReplayedNonces() public {
        uint64 date = SETTLEMENT_DATE;
        Signature memory first = _signature(0, 100, date);
        Signature memory second = _signature(1, 200, date);
        Signature memory skipped = _signature(3, 300, date);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.pushSettlement(1, 200, date, second);

        queue.pushSettlement(0, 100, date, first);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.pushSettlement(0, 100, date, first);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.pushSettlement(3, 300, date, skipped);
        assertEq(queue.nextNonce(), 1);

        queue.pushSettlement(1, 200, date, second);
        assertEq(queue.nextNonce(), 2);
    }

    function testPushSettlementWithoutToken() public {
        vm.expectEmit(address(queue));
        emit IReceivableQueue.PushSettlement(0, -100, SETTLEMENT_DATE, address(0), 0, 100, address(this));
        assertEq(_push(-100), address(0));
        assertEq(queue.deficit(), 100);
        assertEq(queue.nextNonce(), 1);

        assertEq(_push(0), address(0));
        assertEq(queue.deficit(), 100);
        assertEq(queue.nextNonce(), 2);

        assertEq(_push(40), address(0));
        assertEq(queue.deficit(), 60);
        assertEq(_push(60), address(0));
        assertEq(queue.deficit(), 0);
        assertEq(queue.length(), 0);
        assertEq(queue.nextNonce(), 4);
        assertEq(queue.outstanding(), 0);
    }

    function testPushSettlementRejectsMinimumAmount() public {
        Signature memory sig = _signature(0, type(int256).min, SETTLEMENT_DATE);
        vm.expectRevert(IReceivableQueue.InvalidAmount.selector);
        queue.pushSettlement(0, type(int256).min, SETTLEMENT_DATE, sig);
        assertEq(queue.deficit(), 0);
        assertEq(queue.nextNonce(), 0);
    }

    function testSettlementDeficitAndFifoWorkedExample() public {
        address first = _push(100);
        assertEq(queue.borrowPower(first), 100);
        assertEq(queue.outstanding(), 100);
        address second = _push(150);
        assertEq(queue.borrowPower(second), 150);
        assertEq(queue.outstanding(), 250);
        assertEq(_push(-50), address(0));
        assertEq(queue.deficit(), 50);
        assertEq(queue.outstanding(), 250);

        _pay(200);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Distribute(first, 100, stranger);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Pop(first, stranger);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Distribute(second, 100, stranger);
        vm.prank(stranger);
        assertEq(queue.distribute(3), 200);
        assertEq(queue.head(), 1);
        assertEq(queue.paid(first), 100);
        assertEq(queue.paid(second), 100);
        assertEq(queue.outstanding(), 50);

        address third = _push(100);
        assertEq(queue.borrowPower(third), 50);
        assertEq(queue.outstanding(), 100);
        assertEq(queue.deficit(), 0);
        assertEq(queue.tokenAt(2), third);
        assertEq(IReceivableToken(third).nonce(), 3);

        _pay(100);
        assertEq(queue.distribute(3), 100);
        assertEq(queue.head(), 3);
        assertEq(queue.paid(second), 150);
        assertEq(queue.paid(third), 50);
        assertEq(queue.outstanding(), 0);
        assertEq(asset.balanceOf(first), 100);
        assertEq(asset.balanceOf(second), 150);
        assertEq(asset.balanceOf(third), 50);
    }

    function testDistributeBoundAndCarryCredit() public {
        _pay(350);
        assertEq(queue.distribute(10), 0, "no settlement");
        assertEq(asset.balanceOf(address(queue)), 350);

        address first = _push(100);
        address second = _push(100);
        assertEq(queue.distribute(0), 0, "zero bound");
        assertEq(queue.distribute(1), 100, "one token");
        assertEq(queue.paid(first), 100);
        assertEq(queue.paid(second), 0);
        assertEq(queue.head(), 1);
        assertEq(queue.distribute(1), 100);
        assertEq(queue.paid(second), 100);
        assertEq(queue.distribute(10), 0, "all existing tokens are paid");

        address third = _push(200);
        assertEq(queue.distribute(10), 150, "retained credit");
        assertEq(queue.paid(third), 150);
        assertEq(queue.head(), 2);
        assertEq(queue.outstanding(), 50);
        assertEq(queue.distribute(10), 0, "no assets");
        assertEq(asset.balanceOf(address(queue)), 0);
    }

    function testFuzzSettlementAndDistributionInvariants(
        int64[12] memory amounts,
        uint64[12] memory payments,
        uint8[12] memory limits
    ) public {
        int256 signedTotal;
        uint256 assetsReceived;
        for (uint256 i; i < amounts.length; ++i) {
            signedTotal += amounts[i];
            address token = _push(amounts[i]);
            if (token != address(0)) {
                uint256 capacity = queue.borrowPower(token);
                assertEq(token, queue.computeTokenAddress(i));
                vm.prank(acquirer);
                IReceivableToken(token).mint(uint256(payments[i]) % (capacity + 1));
            }
            _pay(payments[i]);
            assetsReceived += payments[i];
            queue.distribute(uint256(limits[i]) % 4);
            _assertInvariants(signedTotal, assetsReceived);
        }
    }

    function _assertInvariants(int256 signedTotal, uint256 assetsReceived) internal view {
        uint256 totalBorrowPower;
        uint256 totalPaid;
        uint256 head = queue.head();
        uint256 length = queue.length();
        assertLe(head, length);
        for (uint256 i; i < length; ++i) {
            address token = queue.tokenAt(i);
            uint256 capacity = queue.borrowPower(token);
            uint256 funded = queue.paid(token);
            assertLe(funded, capacity);
            if (i < head) assertEq(funded, capacity);
            if (i == head) assertLt(funded, capacity);
            if (i > head) assertEq(funded, 0);
            assertLe(IReceivableToken(token).minted(), capacity);
            totalBorrowPower += capacity;
            totalPaid += funded;
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        assertEq(int256(totalBorrowPower) - int256(queue.deficit()), signedTotal);
        assertEq(queue.outstanding(), totalBorrowPower - totalPaid);
        assertEq(assetsReceived, totalPaid + asset.balanceOf(address(queue)));
    }
}
