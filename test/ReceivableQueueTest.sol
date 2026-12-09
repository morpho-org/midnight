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
import {IReceivableTokenFactory} from "../src/periphery/receivable-token/interfaces/IReceivableTokenFactory.sol";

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
    IReceivableTokenFactory internal tokenFactory;
    IReceivableQueueFactory internal factory;
    IReceivableQueue internal queue;

    function setUp() public {
        (signer, signerKey) = makeAddrAndKey("signer");
        asset = new ERC20("Asset", "ASSET");
        vm.mockCall(address(asset), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(6)));

        tokenFactory = IReceivableTokenFactory(deployCode("ReceivableTokenFactory.sol", abi.encode(midnight)));
        vm.expectEmit();
        emit IReceivableQueueFactory.Constructor(address(tokenFactory), address(this));
        factory = IReceivableQueueFactory(deployCode("ReceivableQueueFactory.sol", abi.encode(address(tokenFactory))));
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

    function _predict(uint256 nonce) internal view returns (address) {
        string memory suffix = string.concat(" #", vm.toString(nonce));
        return predictReceivableTokenAddress(
            address(tokenFactory),
            midnight,
            address(queue),
            address(queue),
            address(asset),
            string.concat("Receivable", suffix),
            string.concat("R", suffix),
            bytes32(nonce)
        );
    }

    function _mint(address token, uint256 amount) internal {
        vm.prank(beneficiary);
        queue.mint(token, amount);
    }

    /// FACTORY ///

    function testCreateQueue() public {
        vm.expectEmit(false, true, true, true, address(factory));
        emit IReceivableQueueFactory.CreateQueue(
            address(0), owner, stranger, address(asset), signer, "Receivable", "R", payer
        );
        vm.prank(payer);
        address created = factory.createQueue(owner, stranger, address(asset), signer, "Receivable", "R");
        assertNotEq(created, address(queue), "beneficiary");
        assertTrue(factory.isQueue(created));
        assertEq(factory.tokenFactory(), address(tokenFactory));
        assertEq(IReceivableQueue(created).tokenFactory(), address(tokenFactory));
        assertEq(IReceivableQueue(created).owner(), owner);
        assertEq(IReceivableQueue(created).beneficiary(), stranger);
    }

    /// OWNER ///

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

    function testWhitelist() public {
        IReceivableToken token = IReceivableToken(_submitReport(100));
        assertFalse(token.isWhitelisted(stranger), "not whitelisted");

        vm.prank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.whitelist(stranger);

        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(stranger, owner);
        vm.prank(owner);
        queue.whitelist(stranger);
        assertTrue(queue.isWhitelisted(stranger), "whitelisted on queue");
        assertTrue(token.isWhitelisted(stranger), "whitelisted on existing token");
        assertTrue(IReceivableToken(_submitReport(1)).isWhitelisted(stranger), "whitelisted on future token");

        IReceivableQueue otherQueue =
            IReceivableQueue(factory.createQueue(owner, stranger, address(asset), signer, "Receivable", "R"));
        assertFalse(otherQueue.isWhitelisted(stranger), "other queue not whitelisted");

        // Emits again for an account that is already whitelisted.
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(stranger, owner);
        vm.prank(owner);
        queue.whitelist(stranger);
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

    /// REPORTS ///

    function testSubmitReportByStranger() public {
        address predicted = _predict(0);
        Signature memory sig = _signature(0, 100);
        assertEq(predicted.code.length, 0);
        assertFalse(tokenFactory.isReceivableToken(predicted));

        vm.expectEmit(predicted);
        emit IReceivableToken.Constructor(
            midnight, address(queue), address(queue), address(asset), 6, "Receivable #0", "R #0"
        );
        vm.expectEmit(predicted);
        emit IReceivableToken.SetMintAllowance(address(queue), 100);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.SubmitReport(0, 100, predicted, 100, 0, stranger);
        vm.prank(stranger);
        address created = queue.submitReport(0, 100, sig);
        assertEq(created, predicted);
        assertEq(queue.nextNonce(), 1);
        assertEq(queue.length(), 1);
        assertEq(queue.tokenAt(0), created);
        assertEq(queue.borrowPower(created), 100);

        IReceivableToken token = IReceivableToken(created);
        assertTrue(tokenFactory.isReceivableToken(created), "registered");
        assertTrue(factory.isQueue(token.issuer()), "issued by a queue");
        assertEq(token.issuer(), address(queue), "issuer");
        assertEq(token.settler(), address(queue), "settler");
        assertEq(token.asset(), address(asset), "asset");
        assertEq(token.mintAllowance(address(queue)), 100, "the queue holds the mint allowance");
        assertEq(token.totalSupply(), 0, "supply");
    }

    function testSubmitReportTokenNames() public {
        for (uint256 i; i < 11; ++i) {
            _submitReport(1);
        }
        assertEq(IReceivableToken(queue.tokenAt(9)).name(), "Receivable #9");
        assertEq(IReceivableToken(queue.tokenAt(10)).name(), "Receivable #10");
        assertEq(IReceivableToken(queue.tokenAt(10)).symbol(), "R #10");
        assertEq(queue.tokenAt(10), _predict(10));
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

    /// MINT ///

    function testMint() public {
        IReceivableToken token = IReceivableToken(_submitReport(100));
        assertFalse(queue.isWhitelisted(beneficiary), "not whitelisted");

        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(beneficiary, beneficiary);
        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(address(queue), beneficiary, 60);
        _mint(address(token), 60);
        assertEq(token.balanceOf(beneficiary), 60, "balance");
        assertEq(token.mintAllowance(address(queue)), 40, "remaining borrow power");
        assertTrue(queue.isWhitelisted(beneficiary), "minting whitelists the beneficiary on the queue");

        _mint(address(token), 40);
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        queue.mint(address(token), 1);
    }

    function testMintOnlyBeneficiary() public {
        address token = _submitReport(100);
        vm.prank(owner);
        queue.whitelist(stranger);

        vm.startPrank(stranger);
        vm.expectRevert(IReceivableQueue.NotBeneficiary.selector);
        queue.mint(token, 1);
        vm.expectRevert(IReceivableQueue.NotBeneficiary.selector);
        queue.mintAndRedeem(token, 1, stranger);
        vm.stopPrank();

        // Nobody mints on the token directly: the queue holds the mint allowance.
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        IReceivableToken(token).mint(1, beneficiary);
    }

    function testMintOnlyQueueTokens() public {
        _submitReport(100);
        IReceivableQueue otherQueue =
            IReceivableQueue(factory.createQueue(owner, beneficiary, address(asset), signer, "Other", "O"));
        uint256 nonce = otherQueue.nextNonce();
        address otherToken =
            otherQueue.submitReport(nonce, 100, _sign(signerKey, address(otherQueue), block.chainid, nonce, 100));

        vm.startPrank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotToken.selector);
        queue.mint(otherToken, 1);
        vm.expectRevert(IReceivableQueue.NotToken.selector);
        queue.mintAndRedeem(address(asset), 1, beneficiary);
        vm.stopPrank();
    }

    function testBeneficiaryChangeAppliesToExistingToken() public {
        IReceivableToken token = IReceivableToken(_submitReport(100));
        _mint(address(token), 1);
        vm.prank(owner);
        queue.setBeneficiary(stranger);

        vm.prank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotBeneficiary.selector);
        queue.mint(address(token), 1);
        assertEq(token.balanceOf(beneficiary), 1, "balance kept");
        assertTrue(token.isWhitelisted(beneficiary), "whitelisting kept");
        assertFalse(token.isWhitelisted(stranger), "new beneficiary whitelisted on first mint");

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InsufficientMintAllowance.selector);
        queue.mint(address(token), 100);

        vm.prank(stranger);
        queue.mint(address(token), 99);
        assertEq(token.balanceOf(stranger), 99, "new beneficiary mints the remaining borrow power");
        assertTrue(token.isWhitelisted(stranger));
    }

    function testMintAndRedeem() public {
        IReceivableToken token = IReceivableToken(_submitReport(100));
        _mint(address(token), 30);

        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.NotSettled.selector);
        queue.mintAndRedeem(address(token), 70, stranger);

        _pay(100);
        queue.distribute(1);
        vm.prank(beneficiary);
        queue.mintAndRedeem(address(token), 70, stranger);
        assertEq(asset.balanceOf(stranger), 70, "collected the borrow power not minted");
        assertEq(token.cash(), 30, "cash backs the minted tokens");

        vm.prank(beneficiary);
        assertEq(token.redeem(30, beneficiary), 30, "tokens redeem one for one");
        assertEq(token.cash(), 0);
    }

    /// DISTRIBUTION ///

    function testSettlementDeficitAndFifoWorkedExample() public {
        address first = _submitReport(100);
        assertEq(queue.borrowPower(first), 100);
        address second = _submitReport(150);
        assertEq(queue.borrowPower(second), 150);
        assertEq(_submitReport(-50), address(0));
        assertEq(queue.deficit(), 50);

        // The payment settles the first token in full; the rest waits until it covers the second one.
        _pay(200);
        vm.expectCall(address(asset), abi.encodeCall(IERC20.balanceOf, (address(queue))), 2);
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Distribute(first, 100, stranger);
        vm.expectEmit(first);
        emit IReceivableToken.Settle(100, 100);
        vm.prank(stranger);
        assertEq(queue.distribute(3), 100);
        assertEq(queue.head(), 1);
        assertEq(asset.balanceOf(second), 0);
        assertEq(IReceivableToken(first).settlementSupply(), 100);
        assertEq(IReceivableToken(second).settlementSupply(), 0);

        address third = _submitReport(100);
        assertEq(queue.borrowPower(third), 50);
        assertEq(queue.deficit(), 0);
        assertEq(queue.tokenAt(2), third);
        assertEq(IReceivableToken(third).name(), "Receivable #3");

        _pay(100);
        assertEq(queue.distribute(3), 200);
        assertEq(queue.head(), 3);
        assertEq(asset.balanceOf(first), 100);
        assertEq(asset.balanceOf(second), 150);
        assertEq(asset.balanceOf(third), 50);
        assertEq(IReceivableToken(second).previewRedeem(150), 150);
        assertEq(IReceivableToken(third).previewRedeem(50), 50);
    }

    function testDistributeBoundAndCarryCredit() public {
        _pay(350);
        assertEq(queue.distribute(10), 0, "no settlement");
        assertEq(asset.balanceOf(address(queue)), 350);

        address first = _submitReport(100);
        address second = _submitReport(100);
        assertEq(queue.distribute(0), 0, "zero bound");
        assertEq(queue.distribute(1), 100, "one token");
        assertEq(asset.balanceOf(first), 100);
        assertEq(asset.balanceOf(second), 0);
        assertEq(queue.head(), 1);
        assertEq(queue.distribute(1), 100);
        assertEq(asset.balanceOf(second), 100);
        assertEq(queue.distribute(10), 0, "all existing tokens are settled");

        address third = _submitReport(200);
        assertEq(queue.distribute(10), 0, "retained credit does not cover the token");
        assertEq(queue.head(), 2);
        assertEq(asset.balanceOf(address(queue)), 150);
        assertEq(IReceivableToken(third).settlementSupply(), 0, "not settled");

        _pay(50);
        assertEq(queue.distribute(10), 200, "settled in full");
        assertEq(queue.head(), 3);
        assertEq(asset.balanceOf(third), 200);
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
                assertEq(token, _predict(i));
                _mint(token, uint256(payments[i]) % (capacity + 1));
            }
            _pay(payments[i]);
            assetsReceived += payments[i];
            queue.distribute(uint256(limits[i]) % 4);
            _assertInvariants(signedTotal, assetsReceived);
        }
    }

    function _assertInvariants(int256 signedTotal, uint256 assetsReceived) internal view {
        uint256 totalBorrowPower;
        uint256 totalSettled;
        uint256 head = queue.head();
        uint256 length = queue.length();
        assertLe(head, length);
        for (uint256 i; i < length; ++i) {
            IReceivableToken token = IReceivableToken(queue.tokenAt(i));
            uint256 capacity = queue.borrowPower(address(token));
            assertEq(token.totalSupply() + token.mintAllowance(address(queue)), capacity);
            if (i < head) {
                assertEq(token.settlementSupply(), capacity);
                assertEq(token.settlementAssets(), capacity);
                assertEq(token.cash(), capacity);
                totalSettled += capacity;
            } else {
                assertEq(token.settlementSupply(), 0);
                assertEq(token.cash(), 0);
            }
            totalBorrowPower += capacity;
        }
        // forge-lint: disable-next-line(unsafe-typecast)
        assertEq(int256(totalBorrowPower) - int256(queue.deficit()), signedTotal);
        assertEq(assetsReceived, totalSettled + asset.balanceOf(address(queue)));
    }
}
