// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {WAD} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK, TickLib} from "../src/libraries/TickLib.sol";
import {UtilsLib} from "../src/libraries/UtilsLib.sol";
import {SafeTransferLib} from "../src/libraries/SafeTransferLib.sol";
import {ERC20Lib} from "../src/periphery/libraries/ERC20Lib.sol";
import {BaseTest, LLTV, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {IERC20} from "../src/periphery/receivable-token/interfaces/IERC20.sol";
import {
    IReceivableTokenFactory,
    CREATE_RECEIVABLE_TOKEN_TYPEHASH
} from "../src/periphery/receivable-token/interfaces/IReceivableTokenFactory.sol";
import {ReceivableToken} from "../src/periphery/receivable-token/ReceivableToken.sol";
import {
    IReceivableToken,
    Signature,
    SET_MINT_ALLOWANCE_TYPEHASH,
    EIP712_DOMAIN_TYPEHASH
} from "../src/periphery/receivable-token/interfaces/IReceivableToken.sol";
import {Vm} from "../lib/forge-std/src/Vm.sol";

string constant CREATE_RECEIVABLE_TOKEN_TYPE =
    "CreateReceivableToken(address whitelister,address asset,string name,string symbol,uint256 nonce)";
string constant SET_MINT_ALLOWANCE_TYPE = "SetMintAllowance(uint256 nonce,address account,uint256 amount)";
bytes constant EIP712_DOMAIN_TYPE = "EIP712Domain(uint256 chainId,address verifyingContract)";

contract ReceivableTokenTest is BaseTest {
    using UtilsLib for uint256;

    uint256 internal constant REPORTED = 1_000e18;
    uint256 internal constant OTHER_REPORTED = 500e18;
    uint256 internal constant LENDER_REPORTED = 200e18;
    uint256 internal constant TICK = MAX_TICK - 400; // price < 1, multiple of the default tick spacing.

    address internal payer = makeAddr("payer");
    address internal stranger = makeAddr("stranger");
    address internal signer;
    uint256 internal signerKey;
    address internal otherSigner;
    uint256 internal otherSignerKey;
    address internal minter;
    address internal otherMinter;

    IReceivableTokenFactory internal factory;
    IReceivableToken internal token;
    IReceivableToken internal otherToken;
    uint256 internal maturity;

    function setUp() public override {
        super.setUp();
        (signer, signerKey) = makeAddrAndKey("signer");
        (otherSigner, otherSignerKey) = makeAddrAndKey("otherSigner");
        minter = borrower;
        otherMinter = otherBorrower;
        midnight.enableLltv(WAD);
        maturity = vm.getBlockTimestamp() + 30 days;

        // Midnight's test tokens do not expose decimals.
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(18)));
        factory = IReceivableTokenFactory(deployCode("ReceivableTokenFactory.sol", abi.encode(address(midnight))));
        token = _createToken(signer, signerKey, minter, "Receivable A", "rA");
        token.setMintAllowanceWithSig(minter, REPORTED, _signAllowance(signerKey, 0, block.chainid, minter, REPORTED));
        token.setMintAllowanceWithSig(
            lender, LENDER_REPORTED, _signAllowance(signerKey, 0, block.chainid, lender, LENDER_REPORTED)
        );

        otherToken = _createToken(otherSigner, otherSignerKey, otherMinter, "Receivable B", "rB");
        otherToken.setMintAllowanceWithSig(
            otherMinter, OTHER_REPORTED, _signAllowance(otherSignerKey, 0, block.chainid, otherMinter, OTHER_REPORTED)
        );
        vm.prank(minter);
        token.whitelist(lender);

        deal(address(loanToken), lender, 10 * REPORTED);
        deal(address(loanToken), payer, 10 * REPORTED);
        vm.prank(minter);
        token.approve(address(midnight), type(uint256).max);
    }

    /// HELPERS ///

    function _signAllowance(uint256 key, uint256 nonce, uint256 chainId, address account, uint256 amount)
        internal
        view
        returns (Signature memory)
    {
        return _sign(
            factory, key, chainId, vm.eip712HashStruct(SET_MINT_ALLOWANCE_TYPE, abi.encode(nonce, account, amount))
        );
    }

    function _sign(IReceivableTokenFactory verifyingFactory, uint256 key, uint256 chainId, bytes32 structHash)
        internal
        pure
        returns (Signature memory)
    {
        bytes32 domainSeparator =
            keccak256(abi.encode(keccak256(EIP712_DOMAIN_TYPE), chainId, address(verifyingFactory)));
        bytes32 digest = keccak256(bytes.concat("\x19\x01", domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return Signature({v: v, r: r, s: s});
    }

    function _signCreate(
        uint256 key,
        uint256 chainId,
        address whitelister,
        string memory name,
        string memory symbol,
        uint256 nonce
    ) internal view returns (Signature memory) {
        return _signCreate(factory, key, chainId, whitelister, name, symbol, nonce);
    }

    function _signCreate(
        IReceivableTokenFactory verifyingFactory,
        uint256 key,
        uint256 chainId,
        address whitelister,
        string memory name,
        string memory symbol,
        uint256 nonce
    ) internal view returns (Signature memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(bytes(CREATE_RECEIVABLE_TOKEN_TYPE)),
                whitelister,
                address(loanToken),
                keccak256(bytes(name)),
                keccak256(bytes(symbol)),
                nonce
            )
        );
        return _sign(verifyingFactory, key, chainId, structHash);
    }

    function _createToken(
        address tokenSigner,
        uint256 key,
        address whitelister,
        string memory name,
        string memory symbol
    ) internal returns (IReceivableToken) {
        uint256 nonce = factory.nonces(tokenSigner);
        Signature memory signature = _signCreate(key, block.chainid, whitelister, name, symbol, nonce);
        return IReceivableToken(
            factory.createReceivableToken(tokenSigner, whitelister, address(loanToken), name, symbol, nonce, signature)
        );
    }

    function _encodeSetMintAllowanceWithSig(IReceivableToken verifyingToken, address account, uint256 amount)
        internal
        view
        returns (bytes memory)
    {
        return abi.encodeCall(
            IReceivableToken.setMintAllowanceWithSig,
            (account, amount, _signAllowance(signerKey, verifyingToken.nonce(), block.chainid, account, amount))
        );
    }

    function _reserveToken() internal returns (IReceivableToken) {
        return _createToken(signer, signerKey, minter, "Reserved", "RSV");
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
        token.mint(amount);
    }

    function _whitelistLiquidator() internal {
        vm.prank(minter);
        token.whitelist(liquidator);
    }

    /// @dev Receipts are plain transfers to the token.
    function _pay(IReceivableToken _token, uint256 amount) internal {
        vm.prank(payer);
        SafeTransferLib.safeTransfer(address(loanToken), address(_token), amount);
    }

    /// FACTORY ///

    function testSetMintAllowanceTypeHash() public pure {
        assertEq(SET_MINT_ALLOWANCE_TYPEHASH, keccak256(bytes(SET_MINT_ALLOWANCE_TYPE)), "typehash");
    }

    function testCreateReceivableTokenTypeHash() public pure {
        assertEq(CREATE_RECEIVABLE_TOKEN_TYPEHASH, keccak256(bytes(CREATE_RECEIVABLE_TOKEN_TYPE)), "typehash");
    }

    function testEip712DomainTypeHash() public pure {
        assertEq(EIP712_DOMAIN_TYPEHASH, keccak256(EIP712_DOMAIN_TYPE), "domain typehash");
    }

    function testFactoryConstructorEvent() public {
        vm.expectEmit();
        emit IReceivableTokenFactory.Constructor(address(midnight));
        address created = deployCode("ReceivableTokenFactory.sol", abi.encode(address(midnight)));
        assertEq(IReceivableTokenFactory(created).midnight(), address(midnight), "midnight");
    }

    function testCreateReceivableTokenEvent() public {
        uint256 nonce = factory.nonces(signer);
        Signature memory signature = _signCreate(signerKey, block.chainid, minter, "Fresh", "FRS", nonce);
        vm.recordLogs();
        vm.prank(stranger);
        address created =
            factory.createReceivableToken(signer, minter, address(loanToken), "Fresh", "FRS", nonce, signature);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        Vm.Log memory creation = logs[logs.length - 1];
        assertEq(creation.emitter, address(factory), "emitter");
        assertEq(creation.topics.length, 4, "topics");
        assertEq(creation.topics[0], IReceivableTokenFactory.CreateReceivableToken.selector, "event");
        assertEq(creation.topics[1], bytes32(uint256(uint160(signer))), "signer");
        assertEq(creation.topics[2], bytes32(uint256(uint160(address(loanToken)))), "asset");
        assertEq(creation.topics[3], bytes32(uint256(uint160(created))), "token");
        assertEq(creation.data, abi.encode(minter, "Fresh", "FRS", nonce, stranger), "data");
    }

    function testCreateReceivableTokenRejectsZeroSigner() public {
        vm.expectRevert(IReceivableTokenFactory.InvalidSigner.selector);
        factory.createReceivableToken(address(0), minter, address(loanToken), "Fresh", "FRS", 0, Signature(0, 0, 0));
    }

    function testTransferFromAllowance(uint256 amount) public {
        amount = bound(amount, 0, REPORTED);
        _mint(REPORTED);
        vm.prank(minter);
        token.approve(stranger, REPORTED);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(minter, stranger, REPORTED - amount);
        vm.prank(stranger);
        token.transferFrom(minter, lender, amount);
        assertEq(token.allowance(minter, stranger), REPORTED - amount, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");

        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.InsufficientAllowance.selector);
        token.transferFrom(minter, lender, REPORTED - amount + 1);
    }

    function testTransferFromUnlimitedAllowance(uint256 amount) public {
        amount = bound(amount, 0, REPORTED);
        _mint(REPORTED);
        vm.prank(minter);
        token.approve(stranger, type(uint256).max);
        vm.expectEmit(address(token));
        emit IReceivableToken.Approval(minter, stranger, type(uint256).max);
        vm.prank(stranger);
        token.transferFrom(minter, lender, amount);
        assertEq(token.allowance(minter, stranger), type(uint256).max, "allowance");
        assertEq(token.balanceOf(lender), amount, "transferred");
    }

    function testCreateReceivableToken() public {
        assertTrue(factory.isReceivableToken(address(token)), "isReceivableToken");
        assertEq(token.name(), "Receivable A", "name");
        assertEq(token.symbol(), "rA", "symbol");
        assertTrue(address(token) != address(otherToken), "distinct");
        assertEq(token.whitelister(), minter, "whitelister");
        assertEq(token.signer(), signer, "signer");
        assertEq(otherToken.signer(), otherSigner, "other signer");
        assertEq(token.factory(), address(factory), "factory");
        assertEq(token.nonce(), 0, "nonce");
        assertEq(otherToken.nonce(), 0, "other signer starts at zero");
        assertFalse(token.isWhitelisted(minter), "minter whitelisted on first mint");
        assertTrue(token.isWhitelisted(lender), "lender whitelisted by whitelister");
        assertFalse(otherToken.isWhitelisted(minter), "whitelist is per token");
        assertEq(token.asset(), address(loanToken), "asset");
        assertEq(token.decimals(), 18, "decimals");
        assertEq(factory.midnight(), address(midnight), "factory midnight");
        assertEq(token.midnight(), address(midnight), "token midnight");
        assertTrue(otherToken.isWhitelisted(address(midnight)), "midnight whitelisted");
        assertEq(token.remainingMintAllowance(minter), REPORTED, "minter allowance");
        assertEq(otherToken.remainingMintAllowance(otherMinter), OTHER_REPORTED, "other minter allowance");

        uint256 nonce = factory.nonces(signer);
        Signature memory signature = _signCreate(signerKey, block.chainid, stranger, "Fresh", "FRS", nonce);
        vm.prank(stranger);
        address created =
            factory.createReceivableToken(signer, stranger, address(loanToken), "Fresh", "FRS", nonce, signature);
        assertTrue(factory.isReceivableToken(created), "fresh registered");
        assertEq(IReceivableToken(created).whitelister(), stranger, "fresh whitelister");
        assertEq(IReceivableToken(created).signer(), signer, "fresh signer");
    }

    function testReserveTokenBeforeSettingMintAllowances() public {
        uint256 nonce = factory.nonces(signer);
        bytes32 salt = keccak256(abi.encode(signer, nonce));
        bytes32 initCodeHash = keccak256(type(ReceivableToken).creationCode);
        address predicted =
            address(uint160(uint256(keccak256(abi.encodePacked(hex"ff", address(factory), salt, initCodeHash)))));
        assertEq(predicted.code.length, 0, "not deployed");

        Signature memory signature = _signCreate(signerKey, block.chainid, minter, "Reserved", "RSV", nonce);
        vm.prank(stranger);
        vm.expectRevert(IReceivableTokenFactory.InvalidSignature.selector);
        factory.createReceivableToken(signer, stranger, address(loanToken), "Reserved", "RSV", nonce, signature);
        assertEq(predicted.code.length, 0, "still available");
        assertEq(factory.nonces(signer), nonce, "nonce not consumed");

        vm.prank(stranger);
        IReceivableToken reserved = IReceivableToken(
            factory.createReceivableToken(signer, minter, address(loanToken), "Reserved", "RSV", nonce, signature)
        );
        assertEq(address(reserved), predicted, "address");
        assertTrue(factory.isReceivableToken(address(reserved)), "registered");
        assertEq(reserved.remainingMintAllowance(minter), 0, "unset");
        assertEq(factory.nonces(signer), nonce + 1, "nonce consumed");
        assertNotEq(address(_reserveToken()), predicted, "different nonce");
    }

    function testCreateReceivableTokenRejectsWrongNonceAndChain() public {
        uint256 nonce = factory.nonces(signer);
        Signature memory signature = _signCreate(signerKey, block.chainid, minter, "Reserved", "RSV", nonce + 1);
        vm.expectRevert(IReceivableTokenFactory.InvalidNonce.selector);
        factory.createReceivableToken(signer, minter, address(loanToken), "Reserved", "RSV", nonce + 1, signature);

        signature = _signCreate(signerKey, block.chainid + 1, minter, "Reserved", "RSV", nonce);
        vm.expectRevert(IReceivableTokenFactory.InvalidSignature.selector);
        factory.createReceivableToken(signer, minter, address(loanToken), "Reserved", "RSV", nonce, signature);

        signature = _signCreate(signerKey, block.chainid, minter, "Reserved", "RSV", nonce);
        factory.createReceivableToken(signer, minter, address(loanToken), "Reserved", "RSV", nonce, signature);
        vm.expectRevert(IReceivableTokenFactory.InvalidNonce.selector);
        factory.createReceivableToken(signer, minter, address(loanToken), "Reserved", "RSV", nonce, signature);
    }

    function testSetMintAllowanceBySigner() public {
        IReceivableToken reserved = _reserveToken();

        vm.expectRevert(IReceivableToken.NotSigner.selector);
        vm.prank(stranger);
        reserved.setMintAllowance(minter, REPORTED);

        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(signer, minter, REPORTED);
        vm.prank(signer);
        reserved.setMintAllowance(minter, REPORTED);
        assertEq(reserved.remainingMintAllowance(minter), REPORTED, "allowance set");

        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        vm.prank(signer);
        reserved.setMintAllowance(minter, REPORTED);

        Signature memory signature = _signAllowance(signerKey, reserved.nonce(), block.chainid, minter, REPORTED);
        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        reserved.setMintAllowanceWithSig(minter, REPORTED, signature);
    }

    function testSetMintAllowanceByRelayer() public {
        uint256 nonce = factory.nonces(signer);
        Signature memory signature = _signAllowance(signerKey, nonce, block.chainid, minter, REPORTED);
        IReceivableToken reserved = _reserveToken();

        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(stranger, minter, REPORTED);
        vm.prank(stranger);
        reserved.setMintAllowanceWithSig(minter, REPORTED, signature);
        assertEq(reserved.remainingMintAllowance(minter), REPORTED, "allowance set");

        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        reserved.setMintAllowanceWithSig(minter, REPORTED, signature);

        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        vm.prank(signer);
        reserved.setMintAllowance(minter, REPORTED);

        vm.prank(minter);
        reserved.mint(REPORTED);
        assertEq(reserved.balanceOf(minter), REPORTED, "minted");

        signature = _signAllowance(signerKey, nonce, block.chainid, minter, OTHER_REPORTED);
        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        reserved.setMintAllowanceWithSig(minter, OTHER_REPORTED, signature);
        assertEq(reserved.remainingMintAllowance(minter), 0, "not restored");

        signature = _signAllowance(signerKey, nonce, block.chainid, otherMinter, OTHER_REPORTED);
        reserved.setMintAllowanceWithSig(otherMinter, OTHER_REPORTED, signature);
        assertEq(reserved.remainingMintAllowance(otherMinter), OTHER_REPORTED, "added separately");
    }

    function testSetZeroMintAllowance() public {
        IReceivableToken reserved = _reserveToken();
        Signature memory signature = _signAllowance(signerKey, reserved.nonce(), block.chainid, minter, 0);
        vm.prank(signer);
        reserved.setMintAllowanceWithSig(minter, 0, signature);
        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        reserved.setMintAllowanceWithSig(minter, 0, signature);
        vm.prank(minter);
        reserved.mint(0);
        assertTrue(reserved.isWhitelisted(minter), "included zero allowance can mint zero");
    }

    function testSetMintAllowanceInvalidSignature() public {
        IReceivableToken reserved = _reserveToken();
        IReceivableToken otherReserved = _reserveToken();
        uint256 nonce = reserved.nonce();
        Signature memory validSig = _signAllowance(signerKey, nonce, block.chainid, minter, REPORTED);

        Signature memory wrongKeySig = _signAllowance(otherSignerKey, nonce, block.chainid, minter, REPORTED);
        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        reserved.setMintAllowanceWithSig(minter, REPORTED, wrongKeySig);

        Signature memory zeroSig = Signature({v: 0, r: validSig.r, s: validSig.s});
        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        reserved.setMintAllowanceWithSig(minter, REPORTED, zeroSig);

        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        reserved.setMintAllowanceWithSig(otherMinter, REPORTED, validSig);
        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        reserved.setMintAllowanceWithSig(minter, OTHER_REPORTED, validSig);

        Signature memory wrongChainSig = _signAllowance(signerKey, nonce, block.chainid + 1, minter, REPORTED);
        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        reserved.setMintAllowanceWithSig(minter, REPORTED, wrongChainSig);

        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        otherReserved.setMintAllowanceWithSig(minter, REPORTED, validSig);
        assertEq(reserved.remainingMintAllowance(minter), 0, "unset");
        assertEq(otherReserved.remainingMintAllowance(minter), 0, "other unset");
    }

    function testSetMintAllowanceRejectsCrossFactoryReplay() public {
        IReceivableTokenFactory otherFactory =
            IReceivableTokenFactory(deployCode("ReceivableTokenFactory.sol", abi.encode(address(midnight))));
        uint256 nonce = token.nonce();
        Signature memory createSignature =
            _signCreate(otherFactory, signerKey, block.chainid, minter, "Receivable A", "rA", nonce);
        IReceivableToken sameNonceToken = IReceivableToken(
            otherFactory.createReceivableToken(
                signer, minter, address(loanToken), "Receivable A", "rA", nonce, createSignature
            )
        );

        Signature memory allowanceSignature = _signAllowance(signerKey, nonce, block.chainid, otherMinter, REPORTED);
        token.setMintAllowanceWithSig(otherMinter, REPORTED, allowanceSignature);
        vm.expectRevert(IReceivableToken.InvalidSignature.selector);
        sameNonceToken.setMintAllowanceWithSig(otherMinter, REPORTED, allowanceSignature);

        allowanceSignature = _sign(
            otherFactory,
            signerKey,
            block.chainid,
            vm.eip712HashStruct(SET_MINT_ALLOWANCE_TYPE, abi.encode(nonce, otherMinter, REPORTED))
        );
        sameNonceToken.setMintAllowanceWithSig(otherMinter, REPORTED, allowanceSignature);
        assertEq(sameNonceToken.remainingMintAllowance(otherMinter), REPORTED, "other factory allowance");
    }

    function testMulticallSetsMintAllowances() public {
        IReceivableToken reserved = _reserveToken();
        bytes[] memory calls = new bytes[](2);
        calls[0] = _encodeSetMintAllowanceWithSig(reserved, minter, REPORTED);
        calls[1] = _encodeSetMintAllowanceWithSig(reserved, otherMinter, OTHER_REPORTED);

        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(stranger, minter, REPORTED);
        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(stranger, otherMinter, OTHER_REPORTED);
        vm.prank(stranger);
        reserved.multicall(calls);
        assertEq(reserved.remainingMintAllowance(minter), REPORTED, "first allowance");
        assertEq(reserved.remainingMintAllowance(otherMinter), OTHER_REPORTED, "second allowance");
    }

    function testMulticallSetsMintAllowancesDirectlyOnlyForSigner() public {
        IReceivableToken reserved = _reserveToken();
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeCall(IReceivableToken.setMintAllowance, (minter, REPORTED));
        calls[1] = abi.encodeCall(IReceivableToken.setMintAllowance, (otherMinter, OTHER_REPORTED));

        vm.expectRevert(IReceivableToken.NotSigner.selector);
        vm.prank(stranger);
        reserved.multicall(calls);

        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(signer, minter, REPORTED);
        vm.expectEmit(address(reserved));
        emit IReceivableToken.SetMintAllowance(signer, otherMinter, OTHER_REPORTED);
        vm.prank(signer);
        reserved.multicall(calls);
        assertEq(reserved.remainingMintAllowance(minter), REPORTED, "first allowance");
        assertEq(reserved.remainingMintAllowance(otherMinter), OTHER_REPORTED, "second allowance");
    }

    function testMulticallRevertsAllAllowanceUpdates() public {
        IReceivableToken reserved = _reserveToken();
        bytes[] memory calls = new bytes[](2);
        calls[0] = _encodeSetMintAllowanceWithSig(reserved, minter, REPORTED);
        calls[1] = calls[0];
        vm.expectRevert(IReceivableToken.MintAllowanceAlreadySet.selector);
        reserved.multicall(calls);
        assertEq(reserved.remainingMintAllowance(minter), 0, "allowance rolled back");

        calls[1] = _encodeSetMintAllowanceWithSig(reserved, otherMinter, OTHER_REPORTED);
        reserved.multicall(calls);
        assertEq(reserved.remainingMintAllowance(minter), REPORTED, "first allowance can be set again");
    }

    function testCallbacksValidateMarketBeforeAnyAllowanceIsSet() public {
        IReceivableToken reserved = _reserveToken();
        Market memory market = _market();
        market.collateralParams[0].token = address(reserved);
        market.loanToken = address(0);
        bytes32 id = toId(market);
        bytes memory collateralIndex = abi.encode(uint256(0));

        vm.prank(minter);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        reserved.mint(REPORTED);

        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidRepayment.selector);
        reserved.onRepay(id, market, 0, minter, collateralIndex);

        vm.prank(address(midnight));
        vm.expectRevert(IReceivableToken.InvalidLiquidation.selector);
        reserved.onLiquidate(stranger, id, market, 0, 0, 0, minter, address(reserved), "", 0);
    }

    function testDecimalsMirrorAsset() public {
        uint256 nonce = factory.nonces(signer);
        vm.mockCall(address(loanToken), abi.encodeWithSelector(IERC20.decimals.selector), abi.encode(uint8(6)));
        Signature memory signature = _signCreate(signerKey, block.chainid, minter, "Six", "SIX", nonce);
        vm.expectEmit();
        emit IReceivableToken.Constructor(address(midnight), address(loanToken), minter, signer, "Six", "SIX", 6);
        IReceivableToken created = IReceivableToken(
            factory.createReceivableToken(signer, minter, address(loanToken), "Six", "SIX", nonce, signature)
        );
        assertEq(created.decimals(), 6, "decimals");

        vm.clearMockedCalls();
        ++nonce;
        signature = _signCreate(signerKey, block.chainid, minter, "None", "NONE", nonce);
        vm.expectRevert();
        factory.createReceivableToken(signer, minter, address(loanToken), "None", "NONE", nonce, signature);
        assertEq(factory.nonces(signer), nonce, "nonce not consumed by failed deployment");
    }

    /// MINT ///

    function testMint(uint256 amount) public {
        amount = bound(amount, 1, REPORTED);
        vm.expectEmit(address(token));
        emit IReceivableToken.Mint(minter, amount);
        _mint(amount);
        assertEq(token.balanceOf(minter), amount, "balance");
        assertEq(token.totalSupply(), amount, "supply");
        assertEq(token.remainingMintAllowance(minter), REPORTED - amount, "remaining");
    }

    function testMintUpToCapacity() public {
        _mint(600e18);
        _mint(400e18);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        _mint(1);
    }

    function testRedeemingDoesNotRestoreMintingCapacity() public {
        _mint(REPORTED);
        _pay(token, REPORTED + 1);
        vm.prank(minter);
        token.redeem(REPORTED, minter);
        assertEq(token.cash(), 1, "excess receipts");
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        _mint(1);
    }

    function testMintOtherMinter() public {
        vm.prank(otherMinter);
        otherToken.mint(OTHER_REPORTED);
        assertEq(otherToken.balanceOf(otherMinter), OTHER_REPORTED, "balance");

        // Allowances are per token.
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        otherToken.mint(1);
    }

    function testMintByAnotherAccountWithAllowance() public {
        vm.prank(lender);
        token.mint(LENDER_REPORTED);
        assertEq(token.balanceOf(lender), LENDER_REPORTED, "lender balance");
        assertEq(token.remainingMintAllowance(lender), 0, "lender remaining");

        vm.prank(lender);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        token.mint(1);

        // Allowances are per account: the minter's is untouched.
        _mint(REPORTED);
        assertEq(token.totalSupply(), REPORTED + LENDER_REPORTED, "supply");
    }

    function testMintRejectsUnlistedAccount() public {
        vm.startPrank(stranger);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        token.mint(1);
        vm.expectRevert(IReceivableToken.ExceedsReceivables.selector);
        token.mint(0);
        vm.stopPrank();
        assertFalse(token.isWhitelisted(stranger), "stranger not whitelisted");
    }

    /// EXCESS RECEIPTS ///

    function testExcessReceiptsAreExtractedByMintingAndRedeeming() public {
        _mint(300e18);
        _pay(token, 500e18);

        // The minter takes the 200 of excess by minting within its allowance and redeeming.
        _mint(200e18);
        vm.prank(minter);
        token.redeem(200e18, minter);
        assertEq(loanToken.balanceOf(minter), 200e18, "extracted");
        assertEq(token.cash(), 300e18, "cash still backs the outstanding tokens");
        assertEq(token.totalSupply(), 300e18, "supply");

        // Beyond the cash held, minting works but redeeming waits for the receipts.
        _mint(300e18);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.redeem(300e18 + 1, minter);
    }

    /// REDEEM ///

    function testRedeemAtFace(uint256 amount) public {
        amount = bound(amount, 1, REPORTED);
        _mint(amount);
        vm.prank(minter);
        token.transfer(lender, amount);
        _pay(token, amount);

        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(lender, address(0), amount);
        vm.expectEmit(address(token));
        emit IReceivableToken.Redeem(lender, lender, amount);
        vm.prank(lender);
        token.redeem(amount, lender);

        assertEq(loanToken.balanceOf(lender), 10 * REPORTED + amount, "lender cash");
        assertEq(token.totalSupply(), 0, "supply");
        assertEq(token.cash(), 0, "cash");
    }

    function testRedeemRequiresCash() public {
        _mint(100e18);
        _pay(token, 60e18);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        token.redeem(60e18 + 1, minter);
        vm.prank(minter);
        token.redeem(60e18, minter);
        assertEq(loanToken.balanceOf(minter), 60e18, "cash");
    }

    function testRedeemInsufficientBalance() public {
        _mint(1);
        _pay(token, 2);
        vm.prank(minter);
        vm.expectRevert(IReceivableToken.InsufficientBalance.selector);
        token.redeem(2, minter);
    }

    /// WHITELIST ///

    function testWhitelistWithoutMinting() public {
        assertFalse(token.isWhitelisted(stranger), "not whitelisted");
        vm.expectEmit(address(token));
        emit IReceivableToken.Whitelist(stranger);
        vm.prank(minter);
        token.whitelist(stranger);
        assertTrue(token.isWhitelisted(stranger), "whitelisted");
        assertEq(token.balanceOf(stranger), 0, "balance");
        assertEq(token.totalSupply(), 0, "supply");
        assertEq(token.remainingMintAllowance(stranger), 0, "remaining");
    }

    function testWhitelistOnlyWhitelister() public {
        vm.prank(stranger);
        vm.expectRevert(IReceivableToken.NotWhitelister.selector);
        token.whitelist(stranger);
        assertFalse(token.isWhitelisted(stranger), "stranger not whitelisted");
    }

    function testWhitelistEmitsForAlreadyWhitelistedAccount() public {
        _mint(1);
        assertTrue(token.isWhitelisted(lender), "already whitelisted");
        vm.expectEmit(address(token));
        emit IReceivableToken.Whitelist(lender);
        vm.prank(minter);
        token.whitelist(lender);

        assertTrue(token.isWhitelisted(lender), "still whitelisted");
        vm.prank(minter);
        token.transfer(lender, 1);
        assertEq(token.balanceOf(lender), 1, "received");
    }

    function testMintWhitelists() public {
        assertFalse(token.isWhitelisted(minter), "not whitelisted");
        vm.expectEmit(address(token));
        emit IReceivableToken.Whitelist(minter);
        _mint(1);
        assertTrue(token.isWhitelisted(minter), "whitelisted");

        // A second mint does not emit Whitelist again.
        vm.recordLogs();
        _mint(1);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IReceivableToken.Whitelist.selector, "no second Whitelist");
        }
    }

    function testMintDoesNotEmitWhitelistForExplicitlyWhitelistedAccount() public {
        assertTrue(token.isWhitelisted(lender), "already whitelisted");
        vm.recordLogs();
        vm.prank(lender);
        token.mint(1);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IReceivableToken.Whitelist.selector, "no Whitelist");
        }
        assertEq(token.balanceOf(lender), 1, "minted balance");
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

    function testTokenIsWhitelisted() public view {
        assertTrue(token.isWhitelisted(address(token)), "token whitelisted");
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
        (uint256 units, uint256 collateral) = _borrowAndPay(market);
        uint256 balanceBefore = loanToken.balanceOf(minter);
        _authorizeRepay();

        vm.expectEmit(address(token));
        emit IReceivableToken.Transfer(address(token), address(0), units);
        vm.expectEmit(address(token));
        emit IReceivableToken.RedeemRepaid(id, minter, units);
        _repayThroughToken(market, units);

        assertEq(midnight.debt(id, minter), 0, "debt repaid");
        assertEq(midnight.collateral(id, minter, 0), collateral - units, "remaining collateral");
        assertEq(token.balanceOf(address(token)), 0, "tokens burned");
        assertEq(token.totalSupply(), collateral - units, "supply");
        assertEq(token.cash(), collateral - units, "cash");
        assertEq(loanToken.balanceOf(minter), balanceBefore, "borrower assets untouched");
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
        assertEq(midnight.debt(id, minter), units - repaid, "remaining debt");
        assertEq(midnight.collateral(id, minter, 0), collateral - repaid, "remaining collateral");
        assertTrue(midnight.isHealthy(market, id, minter), "healthy");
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

    function testOnRepayInsufficientCash() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        _authorizeRepay();
        deal(address(loanToken), address(token), units - 1);
        vm.expectRevert(IReceivableToken.InsufficientCash.selector);
        _repayThroughToken(market, units);
        assertEq(midnight.debt(toId(market), minter), units, "debt unchanged");
    }

    function testOnRepayMalformedData() public {
        Market memory market = _market();
        vm.prank(minter);
        vm.expectRevert();
        midnight.repay(market, 0, minter, address(token), "");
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
        midnight.setIsAuthorized(minter, true, stranger);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, stranger);
        take(units, stranger, _buyOffer(market));
        vm.prank(stranger);
        midnight.setIsAuthorized(address(token), true, stranger);
        assertFalse(token.isWhitelisted(stranger), "borrower has no whitelist leaf");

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
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        take(units, minter, _buyOffer(market));
        _pay(token, collateral);
        return (units, collateral);
    }

    function _liquidateThroughToken(Market memory market, uint256 repaidUnits) internal returns (uint256, uint256) {
        vm.prank(stranger);
        return midnight.liquidate(market, 0, 0, repaidUnits, minter, true, address(token), address(token), "");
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
        emit IReceivableToken.RedeemSeized(stranger, id, minter, seized, units);
        (uint256 seizedAssets, uint256 repaid) = _liquidateThroughToken(market, units);

        assertEq(seizedAssets, seized, "seized");
        assertEq(repaid, units, "repaid");
        assertEq(midnight.debt(id, minter), 0, "debt repaid");
        assertEq(midnight.collateral(id, minter, 0), collateral - seized, "collateral seized");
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
        midnight.liquidate(market, 0, 0, units, minter, true, liquidator, address(0), "");
    }

    function testOnLiquidateOnlyMidnight() public {
        Market memory market = _market(LLTV);
        vm.expectRevert(IReceivableToken.NotMidnight.selector);
        token.onLiquidate(stranger, toId(market), market, 0, 0, 0, minter, address(token), "", 0);
    }

    function testOnLiquidateRequiresTokenAsReceiver() public {
        Market memory market = _market(LLTV);
        (uint256 units,) = _borrowAndPay(market);
        vm.warp(maturity + 1 hours);
        _whitelistLiquidator();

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
        (uint256 units,) = _borrowAndPay(market);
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
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        take(units, minter, _buyOffer(market));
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
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        assertEq(token.balanceOf(address(midnight)), collateral, "midnight balance");

        // Midnight is whitelisted without ever proving a leaf.
        assertTrue(token.isWhitelisted(address(midnight)), "midnight whitelisted");

        vm.prank(minter);
        midnight.withdrawCollateral(market, 0, collateral, minter, minter);
        assertEq(midnight.collateral(id, minter, 0), 0, "collateral withdrawn");
        assertEq(token.balanceOf(minter), collateral, "borrower got the tokens back");
    }

    function testZeroValueLiquidationToAnyReceiver() public {
        Market memory market = _market(LLTV);
        bytes32 id = toId(market);
        uint256 units = 600e18;
        uint256 collateral = units.mulDivUp(WAD, LLTV);

        _mint(collateral);
        vm.prank(minter);
        midnight.supplyCollateral(market, 0, collateral, minter);
        take(units, minter, _buyOffer(market));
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

        // The receipts arrive, backing the collateral.
        _pay(token, units);
        assertEq(token.cash(), units, "cash");

        // After maturity, a whitelisted liquidator repays the debt, seizes the collateral and redeems it at face.
        vm.warp(maturity + 1);
        _whitelistLiquidator();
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
    }
}
