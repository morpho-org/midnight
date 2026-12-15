// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../lib/forge-std/src/Test.sol";
import {ERC20} from "./erc20s/ERC20.sol";
import {predictReceivableTokenAddress} from "./helpers/PredictReceivableTokenAddress.sol";
import {IERC20} from "../src/periphery/receivable-token/interfaces/IERC20.sol";
import {IReceivableQueue, Signature} from "../src/periphery/receivable-token/interfaces/IReceivableQueue.sol";
import {IReceivableQueueFactory} from "../src/periphery/receivable-token/interfaces/IReceivableQueueFactory.sol";
import {IReceivableToken} from "../src/periphery/receivable-token/interfaces/IReceivableToken.sol";

contract ReceivableQueueTest is Test {
    bytes32 internal constant REPORT_TYPEHASH = keccak256("Report(uint256 nonce,int256 amount)");
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(uint256 chainId,address verifyingContract)");

    address internal midnight = makeAddr("midnight");
    address internal owner = makeAddr("owner");
    address internal beneficiary = makeAddr("beneficiary");
    address internal payer = makeAddr("payer");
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
        queue = IReceivableQueue(factory.createQueue(owner, beneficiary, address(asset), signer, "Receivable", "R"));
        deal(address(asset), payer, type(uint128).max);
    }

    function _sign(uint256 key, address verifyingQueue, uint256 chainId, uint256 nonce, int256 amount)
        internal
        pure
        returns (Signature memory)
    {
        bytes32 structHash = keccak256(abi.encode(REPORT_TYPEHASH, nonce, amount));
        bytes32 separator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, chainId, verifyingQueue));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, keccak256(bytes.concat("\x19\x01", separator, structHash)));
        return Signature({v: v, r: r, s: s});
    }

    function _signature(uint256 nonce, int256 amount) internal view returns (Signature memory) {
        return _sign(signerKey, address(queue), block.chainid, nonce, amount);
    }

    function _submitReport(int256 amount) internal returns (address) {
        uint256 nonce = queue.nextNonce();
        return queue.submitReport(nonce, amount, _signature(nonce, amount));
    }

    function _pay(uint256 amount) internal {
        vm.prank(payer);
        assertTrue(asset.transfer(address(queue), amount));
    }

    function testCreateQueue() public {
        vm.expectEmit(false, true, true, true, address(factory));
        emit IReceivableQueueFactory.CreateQueue(
            address(0), owner, stranger, address(asset), signer, "Receivable", "R", payer
        );
        vm.prank(payer);
        address created = factory.createQueue(owner, stranger, address(asset), signer, "Receivable", "R");
        assertNotEq(created, address(queue), "beneficiary");
        assertTrue(factory.isQueue(created));
        assertEq(IReceivableQueue(created).factory(), address(factory));
        assertEq(IReceivableQueue(created).midnight(), midnight);
        assertEq(IReceivableQueue(created).owner(), owner);
        assertEq(IReceivableQueue(created).beneficiary(), stranger);
    }

    function testSetOwner() public {
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.setOwner(stranger);

        vm.expectEmit(address(queue));
        emit IReceivableQueue.SetOwner(stranger, owner);
        vm.prank(owner);
        queue.setOwner(stranger);
        assertEq(queue.owner(), stranger);
        assertEq(queue.beneficiary(), beneficiary);

        vm.prank(owner);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.setBeneficiary(payer);

        vm.prank(stranger);
        queue.setBeneficiary(payer);
        assertEq(queue.beneficiary(), payer);
    }

    function testSetBeneficiary() public {
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.setBeneficiary(stranger);

        vm.expectEmit(address(queue));
        emit IReceivableQueue.SetBeneficiary(stranger, owner);
        vm.prank(owner);
        queue.setBeneficiary(stranger);
        assertEq(queue.beneficiary(), stranger);
    }

    function testWhitelistAfterOwnershipTransfer() public {
        vm.prank(owner);
        queue.whitelist(beneficiary);

        vm.prank(owner);
        queue.setOwner(stranger);
        assertTrue(queue.isWhitelisted(beneficiary));

        vm.prank(owner);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.whitelist(payer);

        vm.prank(stranger);
        queue.whitelist(payer);
        assertTrue(queue.isWhitelisted(payer));
    }

    function testMulticallWhitelist() public {
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IReceivableQueue.whitelist, (beneficiary));
        calls[1] = abi.encodeCall(IReceivableQueue.whitelist, (payer));

        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(beneficiary, owner);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(payer, owner);
        vm.prank(owner);
        queue.multicall(calls);

        assertTrue(queue.isWhitelisted(beneficiary));
        assertTrue(queue.isWhitelisted(payer));
    }

    function testMulticallRevertsAfterOwnerChange() public {
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IReceivableQueue.setOwner, (stranger));
        calls[1] = abi.encodeCall(IReceivableQueue.whitelist, (payer));

        vm.prank(owner);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.multicall(calls);

        assertEq(queue.owner(), owner);
        assertFalse(queue.isWhitelisted(payer));
    }

    function testRegisterTokenOnlyQueue() public {
        address predicted = predictReceivableTokenAddress(address(queue), 0);
        assertFalse(factory.isReceivableToken(predicted));
        vm.prank(stranger);
        vm.expectRevert(IReceivableQueueFactory.NotQueue.selector);
        factory.registerToken(predicted);

        assertEq(_submitReport(100), predicted);
        assertTrue(factory.isReceivableToken(predicted));
        assertFalse(factory.isReceivableToken(address(queue)));
    }

    function testSubmitReportByStranger() public {
        address predicted = predictReceivableTokenAddress(address(queue), 0);
        Signature memory sig = _signature(0, 100);
        assertEq(predicted.code.length, 0);

        vm.expectEmit(address(queue));
        emit IReceivableQueue.SubmitReport(0, 100, predicted, 100, 0, stranger);
        vm.prank(stranger);
        address created = queue.submitReport(0, 100, sig);
        assertEq(created, predicted);
        assertEq(queue.nextNonce(), 1);
        assertEq(queue.length(), 1);
        assertEq(queue.tokenAt(0), created);
        assertEq(queue.borrowPower(created), 100);
        assertEq(queue.paid(created), 0);
    }

    function testSubmitReportInvalidSignature() public {
        Signature memory sig = _signature(0, 100);
        Signature memory wrongKey = _sign(uint256(1), address(queue), block.chainid, 0, 100);
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.submitReport(0, 100, wrongKey);

        Signature memory invalidV = Signature({v: 0, r: sig.r, s: sig.s});
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.submitReport(0, 100, invalidV);

        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.submitReport(0, -100, sig);

        IReceivableQueue otherQueue =
            IReceivableQueue(factory.createQueue(owner, stranger, address(asset), signer, "Receivable", "R"));
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        otherQueue.submitReport(0, 100, sig);
        assertEq(otherQueue.nextNonce(), 0);

        Signature memory wrongChain = _sign(signerKey, address(queue), block.chainid + 1, 0, 100);
        vm.expectRevert(IReceivableQueue.InvalidSignature.selector);
        queue.submitReport(0, 100, wrongChain);
        assertEq(queue.nextNonce(), 0);
    }

    function testSubmitReportOutOfOrderSkippedAndReplayedNonces() public {
        Signature memory first = _signature(0, 100);
        Signature memory second = _signature(1, 200);
        Signature memory skipped = _signature(3, 300);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.submitReport(1, 200, second);

        queue.submitReport(0, 100, first);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.submitReport(0, 100, first);
        vm.expectRevert(IReceivableQueue.InvalidNonce.selector);
        queue.submitReport(3, 300, skipped);
        assertEq(queue.nextNonce(), 1);

        queue.submitReport(1, 200, second);
        assertEq(queue.nextNonce(), 2);
    }

    function testSubmitReportWithoutToken() public {
        vm.expectEmit(address(queue));
        emit IReceivableQueue.SubmitReport(0, -100, address(0), 0, 100, address(this));
        assertEq(_submitReport(-100), address(0));
        assertEq(queue.deficit(), 100);
        assertEq(queue.nextNonce(), 1);

        assertEq(_submitReport(0), address(0));
        assertEq(queue.deficit(), 100);
        assertEq(queue.nextNonce(), 2);

        assertEq(_submitReport(40), address(0));
        assertEq(queue.deficit(), 60);
        assertEq(_submitReport(60), address(0));
        assertEq(queue.deficit(), 0);
        assertEq(queue.length(), 0);
        assertEq(queue.nextNonce(), 4);
    }

    function testSubmitReportRejectsMinimumAmount() public {
        Signature memory sig = _signature(0, type(int256).min);
        vm.expectRevert(IReceivableQueue.InvalidAmount.selector);
        queue.submitReport(0, type(int256).min, sig);
        assertEq(queue.deficit(), 0);
        assertEq(queue.nextNonce(), 0);
    }

    function testSettlementDeficitAndFifoWorkedExample() public {
        address first = _submitReport(100);
        assertEq(queue.borrowPower(first), 100);
        address second = _submitReport(150);
        assertEq(queue.borrowPower(second), 150);
        assertEq(_submitReport(-50), address(0));
        assertEq(queue.deficit(), 50);

        _pay(200);
        vm.expectCall(address(asset), abi.encodeCall(IERC20.balanceOf, (address(queue))), 2);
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

        address third = _submitReport(100);
        assertEq(queue.borrowPower(third), 50);
        assertEq(queue.deficit(), 0);
        assertEq(queue.tokenAt(2), third);
        assertEq(IReceivableToken(third).nonce(), 3);

        _pay(100);
        assertEq(queue.distribute(3), 100);
        assertEq(queue.head(), 3);
        assertEq(queue.paid(second), 150);
        assertEq(queue.paid(third), 50);
        assertEq(asset.balanceOf(first), 100);
        assertEq(asset.balanceOf(second), 150);
        assertEq(asset.balanceOf(third), 50);
    }

    function testDistributeBoundAndCarryCredit() public {
        _pay(350);
        assertEq(queue.distribute(10), 0, "no settlement");
        assertEq(asset.balanceOf(address(queue)), 350);

        address first = _submitReport(100);
        address second = _submitReport(100);
        assertEq(queue.distribute(0), 0, "zero bound");
        assertEq(queue.distribute(1), 100, "one token");
        assertEq(queue.paid(first), 100);
        assertEq(queue.paid(second), 0);
        assertEq(queue.head(), 1);
        assertEq(queue.distribute(1), 100);
        assertEq(queue.paid(second), 100);
        assertEq(queue.distribute(10), 0, "all existing tokens are paid");

        address third = _submitReport(200);
        assertEq(queue.distribute(10), 150, "retained credit");
        assertEq(queue.paid(third), 150);
        assertEq(queue.head(), 2);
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
            address token = _submitReport(amounts[i]);
            if (token != address(0)) {
                uint256 capacity = queue.borrowPower(token);
                assertEq(token, predictReceivableTokenAddress(address(queue), i));
                vm.prank(beneficiary);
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
        assertEq(assetsReceived, totalPaid + asset.balanceOf(address(queue)));
    }
}
