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
import {IReceivableQueueFactory} from "../src/periphery/receivable-token/interfaces/IReceivableQueueFactory.sol";
import {
    IReceivableQueue,
    Signature,
    REPORT_TYPEHASH,
    EIP712_DOMAIN_TYPEHASH
} from "../src/periphery/receivable-token/interfaces/IReceivableQueue.sol";
import {IReceivableToken} from "../src/periphery/receivable-token/interfaces/IReceivableToken.sol";
import {Vm} from "../lib/forge-std/src/Vm.sol";

contract ReceivableTokenTest is BaseTest {
    using UtilsLib for uint256;

    uint256 internal constant BORROW_POWER = 1_000e18;
    uint256 internal constant OTHER_BORROW_POWER = 500e18;
    uint256 internal constant TICK = MAX_TICK - 400; // price < 1, multiple of the default tick spacing.

    address internal owner = makeAddr("owner");
    address internal payer = makeAddr("payer");
    address internal stranger = makeAddr("stranger");
    address internal signer;
    uint256 internal signerKey;
    address internal beneficiary;
    address internal otherBeneficiary;

    IReceivableQueueFactory internal factory;
    IReceivableQueue internal queue;
    IReceivableToken internal token;
    IReceivableToken internal otherToken;
    uint256 internal maturity;

    function setUp() public override {
        super.setUp();
        (signer, signerKey) = makeAddrAndKey("signer");
        beneficiary = borrower;
        otherBeneficiary = otherBorrower;
        midnight.enableLltv(WAD);
        maturity = vm.getBlockTimestamp() + 30 days;

        // Midnight's test tokens do not expose decimals.
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(18)));
        factory = IReceivableQueueFactory(deployCode("ReceivableQueueFactory.sol", abi.encode(address(midnight))));
        queue =
            IReceivableQueue(factory.createQueue(owner, beneficiary, address(loanToken), signer, "Receivable A", "rA"));
        IReceivableQueue otherQueue = IReceivableQueue(
            factory.createQueue(owner, otherBeneficiary, address(loanToken), signer, "Receivable B", "rB")
        );
        token = IReceivableToken(_submitReport(queue, 1_000e18));
        otherToken = IReceivableToken(_submitReport(otherQueue, 500e18));
        vm.prank(owner);
        queue.whitelist(lender);

        deal(address(loanToken), lender, 10 * BORROW_POWER);
        deal(address(loanToken), payer, 10 * BORROW_POWER);
        vm.prank(beneficiary);
        token.approve(address(midnight), type(uint256).max);
    }

    /// HELPERS ///

    function _submitReport(IReceivableQueue target, int256 amount) internal returns (address) {
        uint256 nonce = target.nextNonce();
        return target.submitReport(nonce, amount, _sign(target, nonce, amount));
    }

    function _sign(IReceivableQueue target, uint256 nonce, int256 amount) internal view returns (Signature memory) {
        bytes32 structHash = keccak256(abi.encode(REPORT_TYPEHASH, nonce, amount));
        bytes32 domainSeparator = keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, block.chainid, address(target)));
        bytes32 digest = keccak256(bytes.concat("\x19\x01", domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, digest);
        return Signature({v: v, r: r, s: s});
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
        vm.prank(beneficiary);
        token.mint(amount);
    }

    function _whitelistLiquidator() internal {
        vm.prank(owner);
        queue.whitelist(liquidator);
    }

    function _pay(uint256 amount) internal {
        vm.prank(payer);
        SafeTransferLib.safeTransfer(address(loanToken), address(queue), amount);
        queue.distribute(type(uint256).max);
    }

    function testTransferFromAllowance(uint256 amount) public {
        amount = bound(amount, 0, BORROW_POWER);
        _mint(BORROW_POWER);
        vm.prank(beneficiary);
        token.approve(stranger, BORROW_POWER);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(beneficiary, stranger, BORROW_POWER - amount);
        vm.prank(stranger);
        token.transferFrom(beneficiary, lender, amount);
        assertEq(token.allowance(beneficiary, stranger), BORROW_POWER - amount, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InsufficientAllowance.selector);
        token.transferFrom(beneficiary, lender, BORROW_POWER - amount + 1);
    }

    function testTransferFromUnlimitedAllowance(uint256 amount) public {
        amount = bound(amount, 0, BORROW_POWER);
        _mint(BORROW_POWER);
        vm.prank(beneficiary);
        token.approve(stranger, type(uint256).max);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(beneficiary, stranger, type(uint256).max);
        vm.prank(stranger);
        token.transferFrom(beneficiary, lender, amount);
        assertEq(token.allowance(beneficiary, stranger), type(uint256).max, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");
    }

    function testCreateReceivableToken() public view {
        assertTrue(factory.isReceivableToken(address(token)), "isReceivableToken");
        assertEq(token.queue(), address(queue), "queue");
        assertEq(token.name(), "Receivable A #0", "name");
        assertEq(token.symbol(), "rA #0", "symbol");
        assertTrue(address(token) != address(otherToken), "distinct");
        assertEq(IReceivableQueue(token.queue()).beneficiary(), beneficiary, "queue beneficiary");
        assertEq(IReceivableQueue(token.queue()).signer(), signer, "queue signer");
        assertFalse(token.isWhitelisted(beneficiary), "beneficiary whitelisted on first mint");
        assertTrue(token.isWhitelisted(lender), "lender whitelisted by owner");
        assertFalse(otherToken.isWhitelisted(beneficiary), "beneficiary has not minted on other token");
        assertEq(token.asset(), address(loanToken), "asset");
        assertEq(token.decimals(), 18, "decimals");
        assertEq(factory.midnight(), address(midnight), "factory midnight");
        assertEq(token.midnight(), address(midnight), "token midnight");
        assertTrue(otherToken.isWhitelisted(address(midnight)), "midnight whitelisted");
        assertEq(token.borrowPower(), BORROW_POWER, "borrow power");
        assertEq(otherToken.borrowPower(), OTHER_BORROW_POWER, "other borrow power");
        assertEq(token.nonce(), 0, "nonce");
    }

    function testInitializeOnlyQueue() public {
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.NotQueue.selector);
        token.initialize(BORROW_POWER + 1, 1);
    }

    function testDecimalsMirrorAsset() public {
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(6)));
        address predicted = predictReceivableTokenAddress(address(queue), 1);
        vm.expectEmit(predicted);
        emit IReceivableToken.Constructor(address(queue), address(midnight), address(loanToken), 6);
        vm.expectEmit(predicted);
        emit IReceivableToken.Initialize(BORROW_POWER, 1, "Receivable A #1", "rA #1");
        IReceivableToken created = IReceivableToken(_submitReport(queue, 1_000e18));
        assertEq(created.decimals(), 6, "decimals");

        vm.clearMockedCalls();
        Signature memory sig = _sign(queue, 2, 1_000e18);
        vm.expectRevert();
        queue.submitReport(2, 1_000e18, sig);
        assertEq(queue.nextNonce(), 2, "nonce unchanged");
    }

    function testTouchMarketBeforeTokenDeployment() public {
        Market memory market = _market();
        address predicted = predictReceivableTokenAddress(address(queue), 1);
        assertEq(predicted.code.length, 0, "not deployed");
        market.collateralParams[0].token = predicted;
        assertEq(midnight.touchMarket(market), toId(market), "market id");
        assertEq(_submitReport(queue, 1_000e18), predicted, "market collateral");
    }

    /// MINT ///

    function testMint(uint256 amount) public {
        amount = bound(amount, 1, BORROW_POWER);
        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(beneficiary, beneficiary, amount);
        _mint(amount);
        assertEq(token.balanceOf(beneficiary), amount, "balance");
        assertEq(token.totalSupply(), amount, "supply");
        assertEq(token.minted(), amount, "minted");
    }

    function testMintUpToCapacity() public {
        _mint(600e18);
        _mint(400e18);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        _mint(1);
    }

    function testOperatorMintAndRevocation() public {
        vm.expectEmit(address(queue));
        emit IReceivableQueue.SetIsAuthorized(beneficiary, stranger, true);
        vm.prank(beneficiary);
        queue.setIsAuthorized(stranger, true);

        vm.expectEmit(address(token));
        emit IReceivableToken.Whitelist(beneficiary, stranger);
        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(stranger, beneficiary, 1);
        vm.prank(stranger);
        token.mint(1);
        assertEq(token.balanceOf(beneficiary), 1);
        assertEq(token.balanceOf(stranger), 0);
        assertTrue(token.isWhitelisted(beneficiary));
        assertFalse(token.isWhitelisted(stranger));

        vm.expectEmit(address(queue));
        emit IReceivableQueue.SetIsAuthorized(beneficiary, stranger, false);
        vm.prank(beneficiary);
        queue.setIsAuthorized(stranger, false);
        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        token.mint(1);
    }

    function testBeneficiaryChangeAppliesToExistingToken() public {
        _mint(1);
        vm.prank(beneficiary);
        queue.setIsAuthorized(lender, true);
        vm.prank(owner);
        queue.setBeneficiary(stranger);

        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        _mint(1);
        vm.prank(lender);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        token.mint(1);
        assertEq(token.balanceOf(beneficiary), 1);
        assertTrue(token.isWhitelisted(beneficiary));
        assertFalse(token.isWhitelisted(stranger));

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        token.mint(BORROW_POWER);

        vm.prank(stranger);
        token.mint(BORROW_POWER - 1);
        assertEq(token.balanceOf(stranger), BORROW_POWER - 1);
        assertTrue(token.isWhitelisted(stranger));
    }

    function testRedeemingDoesNotRestoreMintingCapacity() public {
        _mint(BORROW_POWER);
        _pay(BORROW_POWER + 1);
        vm.prank(beneficiary);
        token.redeem(BORROW_POWER, beneficiary, beneficiary);
        assertEq(token.cash(), 0, "token funded only up to borrow power");
        assertEq(loanToken.balanceOf(address(queue)), 1, "excess receipts stay in the queue");
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        _mint(1);
    }

    function testMintOnAnotherQueue() public {
        vm.prank(otherBeneficiary);
        otherToken.mint(OTHER_BORROW_POWER);
        assertEq(otherToken.balanceOf(otherBeneficiary), OTHER_BORROW_POWER, "balance");

        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        otherToken.mint(1);
    }

    function testOnlyBeneficiaryCanMintEvenIfCallerIsWhitelisted() public {
        vm.startPrank(lender);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        token.mint(1);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        token.mintAndRedeem(1, lender);
        vm.stopPrank();

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.NotBeneficiary.selector);
        token.mint(0);
        assertFalse(token.isWhitelisted(stranger), "stranger not whitelisted");
    }

    /// EXCESS RECEIPTS ///

    function testMintAndRedeem() public {
        _mint(300e18);
        _pay(500e18);

        vm.prank(beneficiary);
        token.mintAndRedeem(200e18, stranger);
        assertEq(loanToken.balanceOf(stranger), 200e18, "extracted");
        assertEq(token.minted(), 500e18, "minted");
        assertEq(token.cash(), 300e18, "cash still backs the outstanding tokens");
        assertEq(token.totalSupply(), 300e18, "supply");

        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.mintAndRedeem(300e18 + 1, stranger);
        assertEq(token.minted(), 500e18, "failed redemption does not use minting capacity");

        // Beyond the cash held, minting works but redeeming waits for the receipts.
        _mint(300e18);
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.redeem(300e18 + 1, beneficiary, beneficiary);
    }

    function testOperatorMintAndRedeem() public {
        _mint(1);
        _pay(2);
        vm.prank(beneficiary);
        queue.setIsAuthorized(stranger, true);

        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(stranger, beneficiary, stranger, 1);
        vm.prank(stranger);
        token.mintAndRedeem(1, stranger);

        assertEq(token.balanceOf(beneficiary), 1);
        assertEq(token.balanceOf(stranger), 0);
        assertEq(token.minted(), 2);
        assertEq(loanToken.balanceOf(stranger), 1);
    }

    /// REDEEM ///

    function testRedeemAtFace(uint256 amount) public {
        amount = bound(amount, 1, BORROW_POWER);
        _mint(amount);
        vm.prank(beneficiary);
        token.transfer(lender, amount);
        _pay(amount);

        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(lender, address(0), amount);
        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(lender, lender, lender, amount);
        vm.prank(lender);
        token.redeem(amount, lender, lender);

        assertEq(loanToken.balanceOf(lender), 10 * BORROW_POWER + amount, "lender cash");
        assertEq(token.totalSupply(), 0, "supply");
        assertEq(token.cash(), 0, "cash");
    }

    function testRedeemRequiresCash() public {
        _mint(100e18);
        _pay(60e18);
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.redeem(60e18 + 1, beneficiary, beneficiary);
        vm.prank(beneficiary);
        token.redeem(60e18, beneficiary, beneficiary);
        assertEq(loanToken.balanceOf(beneficiary), 60e18, "cash");
    }

    function testRedeemOnBehalf() public {
        _mint(2);
        _pay(2);
        vm.prank(beneficiary);
        token.transfer(lender, 2);

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.Unauthorized.selector);
        token.redeem(1, lender, stranger);

        vm.prank(lender);
        queue.setIsAuthorized(stranger, true);
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(lender, address(0), 1);
        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(stranger, lender, stranger, 1);
        vm.prank(stranger);
        token.redeem(1, lender, stranger);

        assertEq(token.balanceOf(lender), 1);
        assertEq(token.balanceOf(stranger), 0);
        assertEq(loanToken.balanceOf(stranger), 1);

        vm.prank(lender);
        queue.setIsAuthorized(stranger, false);
        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.Unauthorized.selector);
        token.redeem(1, lender, stranger);
    }

    function testRedeemInsufficientBalance() public {
        _mint(1);
        _pay(2);
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.InsufficientBalance.selector);
        token.redeem(2, beneficiary, beneficiary);
    }

    /// WHITELIST ///

    function testWhitelistWithoutMinting() public {
        assertFalse(token.isWhitelisted(stranger), "not whitelisted");
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(stranger, owner);
        vm.prank(owner);
        queue.whitelist(stranger);
        assertTrue(queue.isWhitelisted(stranger), "whitelisted on queue");
        assertTrue(token.isWhitelisted(stranger), "whitelisted");
        assertTrue(IReceivableToken(_submitReport(queue, 1)).isWhitelisted(stranger), "future token whitelisted");
        assertFalse(otherToken.isWhitelisted(stranger), "other queue not whitelisted");
        assertEq(token.balanceOf(stranger), 0, "balance");
        assertEq(token.totalSupply(), 0, "supply");
        assertEq(token.minted(), 0, "minted");
    }

    function testWhitelistOnlyOwner() public {
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableQueue.NotOwner.selector);
        queue.whitelist(stranger);
        assertFalse(token.isWhitelisted(stranger), "stranger not whitelisted");
    }

    function testWhitelistEmitsForAlreadyWhitelistedAccount() public {
        _mint(1);
        assertTrue(token.isWhitelisted(lender), "already whitelisted");
        vm.expectEmit(address(queue));
        emit IReceivableQueue.Whitelist(lender, owner);
        vm.prank(owner);
        queue.whitelist(lender);

        assertTrue(token.isWhitelisted(lender), "still whitelisted");
        vm.prank(beneficiary);
        token.transfer(lender, 1);
        assertEq(token.balanceOf(lender), 1, "received");
    }

    function testMintWhitelists() public {
        assertFalse(token.isWhitelisted(beneficiary), "not whitelisted");
        vm.expectEmit(address(token));
        emit IReceivableToken.Whitelist(beneficiary, beneficiary);
        _mint(1);
        assertTrue(token.isWhitelisted(beneficiary), "whitelisted");
        assertFalse(queue.isWhitelisted(beneficiary), "mint does not whitelist on queue");
        assertFalse(
            IReceivableToken(_submitReport(queue, 1)).isWhitelisted(beneficiary), "mint only whitelists on that token"
        );

        // A second mint does not emit Whitelist again.
        vm.recordLogs();
        _mint(1);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IReceivableToken.Whitelist.selector, "no second Whitelist");
        }
    }

    function testMintDoesNotEmitWhitelistForExplicitlyWhitelistedAccount() public {
        vm.prank(owner);
        queue.whitelist(beneficiary);
        assertTrue(token.isWhitelisted(beneficiary), "already whitelisted");
        vm.recordLogs();
        _mint(1);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IReceivableToken.Whitelist.selector, "no Whitelist");
        }
        assertEq(token.balanceOf(beneficiary), 1, "minted balance");
    }

    function testNonWhitelistedCannotReceive() public {
        _mint(1);
        vm.prank(beneficiary);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        token.transfer(stranger, 1);

        // Zero-value transfers succeed for any account.
        vm.prank(beneficiary);
        token.transfer(stranger, 0);
    }

    function testTokenIsWhitelisted() public view {
        assertTrue(token.isWhitelisted(address(token)), "token whitelisted");
    }

    /// REPAYMENTS ///

    function _repayThroughToken(Market memory market, uint256 units) internal {
        vm.prank(beneficiary);
        midnight.repay(market, units, beneficiary, address(token), abi.encode(uint256(0)));
    }

    function _authorizeRepay() internal {
        vm.prank(beneficiary);
        midnight.setIsAuthorized(address(token), true, beneficiary);
    }

    function testFullRepayThroughToken() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndPay(market);
        uint256 balanceBefore = loanToken.balanceOf(beneficiary);
        _authorizeRepay();

        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(token), address(0), units);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemRepaid(id, beneficiary, units);
        _repayThroughToken(market, units);

        assertEq(midnight.debt(id, beneficiary), 0, "debt repaid");
        assertEq(midnight.collateral(id, beneficiary, 0), collateral - units, "remaining collateral");
        assertEq(token.balanceOf(address(token)), 0, "tokens burned");
        assertEq(token.totalSupply(), collateral - units, "supply");
        assertEq(token.cash(), collateral - units, "cash");
        assertEq(loanToken.balanceOf(beneficiary), balanceBefore, "borrower assets untouched");
        assertEq(loanToken.allowance(address(token), address(midnight)), 0, "approval spent");
        assertEq(midnight.withdrawable(id), units, "withdrawable");
    }

    function testPartialRepayThroughToken(uint256 repaid) public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndPay(market);
        repaid = bound(repaid, 1, units - 1);
        _authorizeRepay();
        _repayThroughToken(market, repaid);
        assertEq(midnight.debt(id, beneficiary), units - repaid, "remaining debt");
        assertEq(midnight.collateral(id, beneficiary, 0), collateral - repaid, "remaining collateral");
        assertTrue(midnight.isHealthy(market, id, beneficiary), "healthy");
    }

    function testOnRepayOnlyMidnight() public {
        Market memory market = _market();
        vm.expectRevert(IReceivableToken.NotMidnight.selector);
        token.onRepay(toId(market), market, 0, beneficiary, abi.encode(uint256(0)));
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

    function testOnRepayInsufficientCash() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        _authorizeRepay();
        deal(address(loanToken), address(token), units - 1);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        _repayThroughToken(market, units);
        assertEq(midnight.debt(toId(market), beneficiary), units, "debt unchanged");
    }

    function testOnRepayMalformedData() public {
        Market memory market = _market();
        vm.prank(beneficiary);
        vm.expectRevert();
        midnight.repay(market, 0, beneficiary, address(token), "");
    }

    function testOnRepayRequiresAuthorization() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        vm.expectRevert(bytes4(keccak256("Unauthorized()")));
        _repayThroughToken(market, units);
    }

    function testOnRepayCannotSelectVictim() public {
        Market memory market = _market(LLTV);
        (uint256 units, uint256 collateral) = _borrowAndPay(market, 300e18);
        _authorizeRepay();
        _mint(collateral);
        vm.prank(stranger);
        midnight.setIsAuthorized(beneficiary, true, stranger);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, collateral, stranger);
        take(units, stranger, _buyOffer(market));
        vm.prank(stranger);
        midnight.setIsAuthorized(address(token), true, stranger);
        assertFalse(token.isWhitelisted(stranger), "borrower is not whitelisted");

        vm.prank(stranger);
        midnight.repay(market, units, stranger, address(token), abi.encode(uint256(0), beneficiary));
        bytes32 id = toId(market);
        assertEq(midnight.debt(id, stranger), 0, "own debt repaid");
        assertEq(midnight.collateral(id, stranger, 0), collateral - units, "own collateral redeemed");
        assertEq(midnight.debt(id, beneficiary), units, "victim debt unchanged");
        assertEq(midnight.collateral(id, beneficiary, 0), collateral, "victim collateral unchanged");
    }

    function testOnRepayZeroUnits() public {
        Market memory market = _market();
        _authorizeRepay();
        _repayThroughToken(market, 0);
        assertEq(token.cash(), 0, "no cash needed");
    }

    /// LIQUIDATIONS ///

    /// @dev Supplies collateral, sells debt on a market with a liquidation incentive and pays the receipts.
    function _borrowAndPay(Market memory market) internal returns (uint256 units, uint256 collateral) {
        return _borrowAndPay(market, 600e18);
    }

    function _borrowAndPay(Market memory market, uint256 units) internal returns (uint256, uint256 collateral) {
        collateral = units.mulDivUp(WAD, LLTV);
        _mint(collateral);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, collateral, beneficiary);
        take(units, beneficiary, _buyOffer(market));
        _pay(collateral);
        return (units, collateral);
    }

    function _liquidateThroughToken(Market memory market, uint256 repaidUnits) internal returns (uint256, uint256) {
        vm.prank(stranger);
        return midnight.liquidate(market, 0, 0, repaidUnits, beneficiary, true, address(token), address(token), "");
    }

    function testPermissionlessLiquidationThroughToken() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        (uint256 units, uint256 collateral) = _borrowAndPay(market);

        // A non-whitelisted liquidator with no capital liquidates after the incentive has fully ramped up.
        vm.warp(maturity + 1 hours);
        assertFalse(token.isWhitelisted(stranger), "liquidator not whitelisted");
        uint256 seized = units.mulDivDown(maxLif(LLTV, LIQUIDATION_CURSOR), WAD);
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(token), address(0), seized);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemSeized(stranger, id, beneficiary, seized, units);
        (uint256 seizedAssets, uint256 repaid) = _liquidateThroughToken(market, units);

        assertEq(seizedAssets, seized, "seized");
        assertEq(repaid, units, "repaid");
        assertEq(midnight.debt(id, beneficiary), 0, "debt repaid");
        assertEq(midnight.collateral(id, beneficiary, 0), collateral - seized, "collateral seized");
        assertEq(loanToken.balanceOf(stranger), seized - units, "liquidator profit");
        assertEq(token.balanceOf(address(token)), 0, "seized tokens burned");
        assertEq(token.balanceOf(stranger), 0, "liquidator holds no token");
        assertEq(token.totalSupply(), collateral - seized, "supply");
        assertEq(token.cash(), collateral - seized, "cash backs the remaining supply");
        assertEq(loanToken.allowance(address(token), address(midnight)), 0, "allowance spent");
        assertEq(midnight.withdrawable(id), units, "lender can withdraw");
    }

    function testNonWhitelistedLiquidatorCannotKeepCollateral() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        vm.warp(maturity + 1 hours);

        deal(address(loanToken), liquidator, units);
        vm.prank(liquidator);
        vm.expectRevert(IReceivableToken.NotWhitelisted.selector);
        midnight.liquidate(market, 0, 0, units, beneficiary, true, liquidator, address(0), "");
    }

    function testOnLiquidateOnlyMidnight() public {
        Market memory market = _market(LLTV);
        vm.expectRevert(IReceivableToken.NotMidnight.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 0, 0, beneficiary, address(token), "", 0);
    }

    function testOnLiquidateRequiresTokenAsReceiver() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        vm.warp(maturity + 1 hours);
        _whitelistLiquidator();

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        midnight.liquidate(market, 0, 0, units, beneficiary, true, liquidator, address(token), "");
    }

    function testOnLiquidateRequiresTokenAsCollateral() public {
        // The token holds stray tokens of its own, which a liquidation of another collateral must not burn.
        _mint(1e18);
        vm.prank(beneficiary);
        token.transfer(address(token), 1e18);

        Market memory market = _market(LLTV);
        market.collateralParams[0].token = address(otherToken);
        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 1e18, 0, beneficiary, address(token), "", 0);
    }

    function testOnLiquidateRequiresAssetAsLoanToken() public {
        Market memory market = _market(LLTV);
        market.loanToken = address(otherToken);
        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 0, 0, beneficiary, address(token), "", 0);
    }

    function testOnLiquidateNeedsNoCapital(uint256 seizedAssets, uint256 elapsed) public {
        // Even when the incentive is close to 1, right after maturity, the seized tokens cover the repaid units.
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        seizedAssets = bound(seizedAssets, 1, units);
        elapsed = bound(elapsed, 1, 1 hours);
        vm.warp(maturity + elapsed);

        vm.prank(stranger);
        (uint256 seized, uint256 repaid) =
            midnight.liquidate(market, 0, seizedAssets, 0, beneficiary, true, address(token), address(token), "");
        assertLe(repaid, seized, "repaid at most seized");
        assertEq(loanToken.balanceOf(stranger), seized - repaid, "liquidator profit");
    }

    function testOnLiquidateRevertsWhenOracleAbovePar() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        vm.warp(maturity + 1);
        oracle1.setPrice(2e36);

        // Above the incentive, the repaid units exceed the seized tokens, so paying the liquidator underflows.
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _liquidateThroughToken(market, units);
    }

    function testOnLiquidateInsufficientCash() public {
        Market memory market = _market(LLTV);
        uint256 units = 600e18;
        uint256 collateral = units.mulDivUp(WAD, LLTV);
        _mint(collateral);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, collateral, beneficiary);
        take(units, beneficiary, _buyOffer(market));
        vm.warp(maturity + 1 hours);

        // The receipts have not arrived.
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        _liquidateThroughToken(market, units);
    }

    function testMidnightAlwaysWhitelisted() public {
        Market memory market = _market();
        bytes32 id = toId(market);
        uint256 collateral = 100e18;

        _mint(collateral);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, collateral, beneficiary);
        assertEq(token.balanceOf(address(midnight)), collateral, "midnight balance");

        // Midnight is whitelisted without ever proving a leaf.
        assertTrue(token.isWhitelisted(address(midnight)), "midnight whitelisted");

        vm.prank(beneficiary);
        midnight.withdrawCollateral(market, 0, collateral, beneficiary, beneficiary);
        assertEq(midnight.collateral(id, beneficiary, 0), 0, "collateral withdrawn");
        assertEq(token.balanceOf(beneficiary), collateral, "borrower got the tokens back");
    }

    function testZeroValueLiquidationToAnyReceiver() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        uint256 units = 600e18;
        uint256 collateral = units.mulDivUp(WAD, LLTV);

        _mint(collateral);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, collateral, beneficiary);
        take(units, beneficiary, _buyOffer(market));
        assertTrue(midnight.isHealthy(market, id, beneficiary), "healthy at par");

        // The market's oracle marks the token down and the position becomes liquidatable before maturity.
        oracle1.setPrice(0.5e36);
        assertFalse(midnight.isHealthy(market, id, beneficiary), "unhealthy after markdown");

        // A (0, 0) liquidation realizes the bad debt without seizing collateral.
        uint256 lossFactorBefore = midnight.lossFactor(id);
        assertFalse(token.isWhitelisted(stranger), "receiver not whitelisted");
        assertEq(stranger.code.length, 0, "receiver is EOA");
        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(midnight), stranger, 0);
        vm.prank(liquidator);
        midnight.liquidate(market, 0, 0, 0, beneficiary, false, stranger, address(0), "");
        assertLt(midnight.debt(id, beneficiary), units, "bad debt realized");
        assertGt(midnight.lossFactor(id), lossFactorBefore, "loss factor increased");
    }

    /// MIDNIGHT FLOW ///

    function testBorrowOnMidnightAndLiquidateAfterMaturity() public {
        Market memory market = _market();
        bytes32 id = toId(market);
        uint256 units = 600e18;

        // The beneficiary mints receivable tokens, pledges them and sells debt.
        _mint(units);
        vm.prank(beneficiary);
        midnight.supplyCollateral(market, 0, units, beneficiary);
        (, uint256 sellerAssets) = take(units, beneficiary, _buyOffer(market));
        assertEq(midnight.debt(id, beneficiary), units, "debt");
        assertEq(sellerAssets, units.mulDivDown(TickLib.tickToPrice(TICK), WAD), "proceeds");
        assertEq(loanToken.balanceOf(beneficiary), sellerAssets, "beneficiary balance");

        // The receipts arrive, backing the collateral.
        _pay(units);
        assertEq(token.cash(), units, "cash");

        // After maturity, a whitelisted liquidator repays the debt, seizes the collateral and redeems it at face.
        vm.warp(maturity + 1);
        _whitelistLiquidator();
        deal(address(loanToken), liquidator, units);
        vm.prank(liquidator);
        (uint256 seized, uint256 repaid) =
            midnight.liquidate(market, 0, 0, units, beneficiary, true, liquidator, address(0), "");
        assertEq(repaid, units, "repaid");
        assertEq(seized, units, "seized");
        assertEq(midnight.debt(id, beneficiary), 0, "debt repaid");

        vm.prank(liquidator);
        token.redeem(seized, liquidator, liquidator);
        assertEq(loanToken.balanceOf(liquidator), units, "liquidator cash");
        assertEq(midnight.withdrawable(id), units, "lender can withdraw");
    }
}
