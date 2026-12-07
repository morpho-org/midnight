// SPDX-License-Identifier: MIT
// SPDX-FileCopyrightText: 2026 Nicolas Consigny <nicolas@ethereum.org>
// Vendored from https://github.com/nconsigny/SPHINCS-/blob/HEAD/src/sha/SLH-DSA-SHA2-128-24verifier.sol
//
// This is one of the two verifiers modeled in that repository's Verity / Lean 4 workbench: the top-level theorem
// `slhDsaSha2_128_24_refines_spec` proves the model refines the functional spec, resting on Lean's logic plus a named
// bridge axiom for byte-addressed memory and an opaque SHA-256 primitive (see verity/SphincsMinusVerifiers/AXIOMS.md).
// That proof is about this assembly as written, so the body below is kept byte-identical to upstream and is excluded
// from forge fmt: only the pragma and the enclosing declaration differ, and `diff` against upstream shows nothing else.
//
// `verify` is external rather than internal, so it lives in this library's own deployed code and callers reach it
// through DELEGATECALL. That gives the assembly the call frame it needs: its own calldata to read the signature from,
// its own memory to write scratch space at absolute offsets, and a frame to `return` from. An internal function would
// have to be rewritten on all three counts, which would put it outside what the Lean proof covers.
//
// The scheme is SLH-DSA-SHA2-128-24, the NIST SP 800-230 parameter set (n = 16, h = 22, d = 1, a = 24, k = 6,
// w = 4), not one of the FIPS 205 parameter sets. Signatures are 3856 bytes and `verify` reverts on any other length.
//
// A public key is PK.seed (16 bytes) followed by PK.root (16 bytes), 32 bytes in total. `verify` takes them as two
// separate words, each holding its 16-byte value left-aligned with a zero low half, and reverts otherwise. How a
// caller stores or transports the pair is its own business; this library only ever sees the two words.
//
// The recommended per-key usage cap is 2^24 signatures, past which a key should be rotated. The cap is a usage
// guideline rather than a hard security cliff: with h = 22 the hypertree is a single XMSS tree of 2^22 one-time WOTS
// leaves and the signing leaf is picked pseudo-randomly from the message digest, so leaf reuse begins around 2^11
// signatures by the birthday bound and is absorbed by the FORS few-time layer.
//
// Being external makes this a linked library: it is deployed once and its address is baked into every contract that
// calls it, so deployments must pass --libraries. Note the call is a DELEGATECALL, so linking the wrong address gives
// that code the caller's storage; the vendored assembly itself contains no SSTORE.
pragma solidity 0.8.34;

// forgefmt: disable-start

/// @title NIST SP 800-230 SLH-DSA-SHA2-128-24
/// @dev Bit-exact FIPS 205 EXTERNAL SLH-DSA.Verify (Algorithm 24) with an EMPTY
///      context string, using the SHA-256 precompile (0x02). "External" means the
///      message is wrapped as M' = toByte(0,1) ‖ toByte(|ctx|,1) ‖ ctx ‖ M before
///      H_msg; with ctx = empty this is M' = 0x00 ‖ 0x00 ‖ M. This matches
///      published NIST/ACVP *external* KAT vectors. Signers must apply the same
///      envelope (prepend 0x00 0x00). (review SLH-X-f1)
///      Parameters (NIST SP 800-230 Table 1):
///        n  = 16   h = 22   d = 1   h' = 22
///        a  = 24   k = 6    w = 4 (lgw=2)   m = 21
///        l1 = 64   l2 = 4   l = 68
///        Sig = 3,856 bytes
///
///      Hash primitives (SHA-256, FIPS 205 §11.2.1, n=16 instance):
///        F     = SHA-256(PK.seed ‖ toByte(0,48) ‖ ADRSc ‖ M1)[0..15]   — 102 B
///        H     = SHA-256(PK.seed ‖ toByte(0,48) ‖ ADRSc ‖ M2)[0..15]   — 118 B
///        T_l   = SHA-256(PK.seed ‖ toByte(0,48) ‖ ADRSc ‖ M)[0..15]    — variable
///        Hmsg  = MGF1-SHA-256(R ‖ PK.seed ‖ SHA-256(R ‖ PK.seed ‖ PK.root ‖ M'), m=21)
///                  M' = 0x00 ‖ 0x00 ‖ M  (external SLH-DSA, empty ctx)
///                  single MGF1 block (21 ≤ 32): SHA-256(R ‖ seed ‖ inner ‖ I2OSP(0,4))[0..20]
///
///      ADRSc (compressed ADRS, 22 bytes, FIPS 205 §11.2):
///        layer(1) ‖ tree(8) ‖ type(1) ‖ <12-byte type-dependent field>
///        Type-dependent field (12 B):
///          WOTS_HASH (0): kp(4) ‖ chain(4) ‖ hash(4)
///          WOTS_PK   (1): kp(4) ‖ 0(8)
///          TREE      (2): 0(4)  ‖ height(4) ‖ index(4)
///          FORS_TREE (3): kp(4) ‖ height(4) ‖ index(4)
///          FORS_ROOTS(4): kp(4) ‖ 0(8)
///        For d=1 the layer and tree fields are always zero.
///
///      ADRSc FIELD-WIDTH NOTE (review SLH-V-f3): this verifier (and the Python
///      signer) write `chain`, `hash`, and `tree_height` as full 4-byte
///      big-endian fields, whereas the sphincs/sphincsplus C reference writes
///      them as single bytes with the adjacent 3 bytes left zero. The SHA-256
///      preimages are byte-identical ONLY because every such value is < 256 at
///      these parameters (chain ∈ [0,67], tree_height ∈ [1,24], WOTS hash step
///      ∈ [0,2]) so the high 3 bytes are zero either way. `kp` and `tree_index`
///      are genuine 4-byte fields on both sides. Any reparameterization that
///      pushed chain/height/hash ≥ 256 would break this equivalence and the
///      "FIPS bit-exact" claim — re-derive the packing before changing w / a /
///      heights / WOTS_LEN.
///
///      Signature layout (3,856 bytes):
///        R(16) | FORS = 6 × (sk 16 + auth 24·16) = 2,400 |
///                       HT  = 1 × (WOTS 68·16 + auth 22·16) = 1,440
///
///      Memory layout for F/H/T_l calls (constant prefix):
///        0x00..0x10  PK.seed value (16 B; bottom 16 B of this 32-B mstore = 0)
///        0x10..0x40  48 zero bytes (= bottom of seed-word + the 32-B zero word at 0x20)
///        0x40..0x56  ADRSc (top 22 B of the 32-B word stored at 0x40)
///        0x56..      payload (M, or L‖R, or roots concat)
///        SHA-256 output → 0x80 for F/H/T_k (32 B); → 0x4A0 for T_l (after large input).
library SlhDsaLib {

    function verify(bytes32 pkSeed, bytes32 pkRoot, bytes32 message, bytes calldata sig)
        external view returns (bool valid)
    {
        assembly {
            let N_MASK := 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF00000000000000000000000000000000

            if iszero(eq(sig.length, 3856)) {
                mstore(0x00, 0x08c379a000000000000000000000000000000000000000000000000000000000)
                mstore(0x04, 0x20)
                mstore(0x24, 18)
                mstore(0x44, "Invalid sig length")
                revert(0x00, 0x64)
            }

            if or(iszero(eq(pkSeed, and(pkSeed, N_MASK))), iszero(eq(pkRoot, and(pkRoot, N_MASK)))) {
                mstore(0x00, 0x08c379a000000000000000000000000000000000000000000000000000000000)
                mstore(0x04, 0x20)
                mstore(0x24, 18)
                mstore(0x44, "Invalid public key")
                revert(0x00, 0x64)
            }

            let seed := pkSeed
            let root := pkRoot
            let sigBase := sig.offset

            // ────────────── Hmsg (FIPS 205 §10.2, SHA-2 category 1) ──────────────
            //   M'    = 0x00 ‖ 0x00 ‖ M  (external envelope, empty ctx)           34 B
            //   inner = SHA-256(R ‖ seed ‖ root ‖ M')                             82 B
            //   Hmsg  = MGF1-SHA-256(R ‖ seed ‖ inner, 21)                        68 B
            //           (single iter since 21 ≤ 32:
            //            SHA-256(R ‖ seed ‖ inner ‖ I2OSP(0,4))[0..20])
            //
            // FIPS 205 EXTERNAL SLH-DSA.Verify: the message handed to H_msg is the
            // wrapped message M' = toByte(0,1) ‖ toByte(|ctx|,1) ‖ ctx ‖ M
            // (FIPS 205 Algorithm 24). This verifier fixes ctx = empty, so
            // M' = 0x00 ‖ 0x00 ‖ M (34 bytes). Signers MUST sign the same M'
            // (prepend 0x00 0x00) — see script/slh_dsa_sha2_128_24_*signer.py.
            //
            // Inner call layout (82 bytes):
            //   0x00..0x10 = R bytes (top of mstore at 0x00; bottom 16 B gets overwritten)
            //   0x10..0x20 = seed (top 16 B of seed-word)
            //   0x20..0x30 = root (top 16 B of root-word)
            //   0x30..0x32 = 0x00 0x00  (toByte(0,1) ‖ toByte(0,1), empty-ctx envelope)
            //   0x32..0x52 = M (full 32 B)
            // Write inner digest to 0x20 (overwrites root; R at 0x00 and seed at 0x10 preserved).
            mstore(0x00, calldataload(sigBase))   // R || calldata junk
            mstore(0x10, seed)                    // seed || zero (junk at 0x20 overwritten next)
            mstore(0x20, root)                    // root || zero
            mstore(0x30, 0)                       // zero 0x30..0x50 -> envelope bytes 0x00 0x00 at 0x30..0x32
            mstore(0x32, message)                 // M at 0x32..0x52
            if iszero(staticcall(gas(), 0x02, 0x00, 0x52, 0x20, 0x20)) { revert(0, 0) }

            // Outer call layout (inner digest now at 0x20..0x40):
            //   0x00..0x10 = R (still there)
            //   0x10..0x20 = seed (still there)
            //   0x20..0x40 = inner (just written)
            //   0x40..0x44 = I2OSP(0, 4)
            mstore(0x40, 0)                       // 4 zero bytes (first 4 of the 32 B mstore)
            if iszero(staticcall(gas(), 0x02, 0x00, 0x44, 0x100, 0x20)) { revert(0, 0) }
            let dWord := mload(0x100)

            // Digest parsing — FIPS 205 §10.2 / Algorithm 13 (fors_pkFromSig)
            // → Algorithm 4 base_2^b(md, k):
            //   total = 0; bits = 0;
            //   for o in 0..k:
            //     while bits < a:  total = (total<<8)|X[in]; in++; bits+=8
            //     bits -= a;  out[o] = (total>>bits) & ((1<<a)-1)
            //
            // For a = 24 (multiple of 8) this collapses to a BIG-ENDIAN
            // 3-byte read:
            //     md[t] = digest[3t]<<16 | digest[3t+1]<<8 | digest[3t+2]
            //
            // Then `leafIdx` is a BE read of digest[18..21] (22 bits, since
            // d = 1 ⇒ tree_idx is empty).  In word form digest[18..21] sits
            // at bit positions 88..111 of dWord, so:
            //     leafIdx = (dWord >> 88) & 0x3FFFFF
            //
            // (Earlier revisions used LSB-first bit accumulation the
            // pre-FIPS-205 SPHINCS+ reference convention.  FIPS 205 / current
            // PQClean is MSB-first, hence BE; we follow the standard)
            let leafIdx := and(shr(88, dWord), 0x3FFFFF)

            // ──────────── Set up the F/H/T_l prefix layout ────────────
            // PK.seed at 0x00 (top 16 = value, bottom 16 = 0); zeros at 0x20..0x40.
            mstore(0x00, seed)
            mstore(0x20, 0)

            // Pre-compute reusable ADRSc bases.
            //   forsBase = (3 << 176) | (leafIdx << 144)            (FORS_TREE, kp=leafIdx)
            //   wotsBase = (leafIdx << 144)                         (WOTS_HASH/PK, kp=leafIdx)
            //   forsRootsBase = (4 << 176) | (leafIdx << 144)       (FORS_ROOTS)
            //   wotsPkBase    = (1 << 176) | (leafIdx << 144)       (WOTS_PK)
            //   treeBase      = (2 << 176)                          (TREE)
            let forsBase := or(shl(176, 3), shl(144, leafIdx))
            let wotsBase := shl(144, leafIdx)
            let forsOff  := 16

            // ──────────────────────── FORS verify ────────────────────────
            for { let t := 0 } lt(t, 6) { t := add(t, 1) } {
                // md[t] = BE read of digest bytes 3t, 3t+1, 3t+2 (FIPS 205
                // base_2^a, a=24 — see Algorithm 4 for the general derivation).
                //   digest[3t]   sits at dWord bits (248-24t)..(255-24t)
                //   digest[3t+1] at (240-24t)..(247-24t)
                //   digest[3t+2] at (232-24t)..(239-24t)
                // Thus: mdT = (dWord >> (232-24t)) & 0xFFFFFF
                //           = byte[3t]<<16 | byte[3t+1]<<8 | byte[3t+2]
                let mdT := and(shr(sub(232, mul(24, t)), dWord), 0xFFFFFF)
                let treeOff := add(forsOff, mul(t, 400))
                let sk := and(calldataload(add(sigBase, treeOff)), N_MASK)

                // Leaf F: ADRS.tree_height = 0, .tree_index = (t << a) | mdT
                mstore(0x40, or(forsBase, shl(80, or(shl(24, t), mdT))))
                mstore(0x56, sk)
                if iszero(staticcall(gas(), 0x02, 0x00, 0x66, 0x80, 0x20)) { revert(0, 0) }
                let node := and(mload(0x80), N_MASK)

                let authPtr := add(sigBase, add(treeOff, 16))
                let pathIdx := mdT
                for { let j := 0 } lt(j, 24) { j := add(j, 1) } {
                    let sibling := and(calldataload(add(authPtr, shl(4, j))), N_MASK)
                    let parentIdx := shr(1, pathIdx)
                    let globalY := or(shl(sub(23, j), t), parentIdx)
                    // ADRSc for H: tree_height = j+1, tree_index = globalY
                    mstore(0x40, or(forsBase, or(shl(112, add(j, 1)), shl(80, globalY))))
                    // Place L at 0x56 and R at 0x66.  Must write L FIRST, then R —
                    // mstore writes 32 bytes, so its bottom 16 land at the following
                    // slot.  If we wrote R (at 0x66) first then L (at 0x56), L's
                    // bottom 16 would overwrite R's value at 0x66.
                    switch and(pathIdx, 1)
                    case 0 { mstore(0x56, node)    mstore(0x66, sibling) }
                    default { mstore(0x56, sibling) mstore(0x66, node) }
                    if iszero(staticcall(gas(), 0x02, 0x00, 0x76, 0x80, 0x20)) { revert(0, 0) }
                    node := and(mload(0x80), N_MASK)
                    pathIdx := parentIdx
                }
                // Stash root at 0x100 + t·32  (out of the 0x40..0x80 scratch zone)
                mstore(add(0x100, shl(5, t)), node)
            }

            // T_k: PKfors = SHA-256(seed ‖ zeros ‖ FORS_ROOTS-ADRSc ‖ roots[0..5])[0..15]
            // Input length = 16 + 48 + 22 + 6·16 = 182 = 0xB6
            mstore(0x40, or(shl(176, 4), shl(144, leafIdx)))
            // Pack roots from 0x100+t·32 (32-B slots) → 0x56+t·16 (packed 16-B).
            // Safe pattern: dst end (0x66+16t) < src start (0x80+32t) for all t≥0
            // (gap = 0x1A + 16t > 0).
            for { let t := 0 } lt(t, 6) { t := add(t, 1) } {
                mstore(add(0x56, shl(4, t)), mload(add(0x100, shl(5, t))))
            }
            if iszero(staticcall(gas(), 0x02, 0x00, 0xB6, 0x80, 0x20)) { revert(0, 0) }
            let currentNode := and(mload(0x80), N_MASK)

            // ──────────────────────── WOTS+ verify ────────────────────────
            let wotsPtr := add(sigBase, add(forsOff, 2400))   // R(16) + FORS(2400)

            // FIPS 205 base_2^b on currentNode (16-byte msg digest, MSB-first):
            //   currentNode holds the 128-bit value in its TOP 16 bytes (high 128 bits).
            //   digit[i] = (currentNode >> (254 - 2·i)) & 3   for i=0..63
            //   csum = Σ (3 - digit[i])         (max 192, fits 8 bits)
            //   csum_digits MSB-first from a single byte:
            //     csum_digit[j] = (csum >> (6 - 2·j)) & 3   for j=0..3
            let csum := 0

            for { let i := 0 } lt(i, 64) { i := add(i, 1) } {
                let digit := and(shr(sub(254, shl(1, i)), currentNode), 3)
                csum := add(csum, sub(3, digit))

                let val := and(calldataload(add(wotsPtr, shl(4, i))), N_MASK)
                let chainBase := or(wotsBase, shl(112, i))
                let steps := sub(3, digit)
                for { let s := 0 } lt(s, steps) { s := add(s, 1) } {
                    // ADRSc WOTS_HASH: kp=leafIdx, chain=i, hash=digit+s
                    mstore(0x40, or(chainBase, shl(80, add(digit, s))))
                    mstore(0x56, val)
                    if iszero(staticcall(gas(), 0x02, 0x00, 0x66, 0x80, 0x20)) { revert(0, 0) }
                    val := and(mload(0x80), N_MASK)
                }
                mstore(add(0x100, shl(5, i)), val)
            }

            for { let j := 0 } lt(j, 4) { j := add(j, 1) } {
                let digit := and(shr(sub(6, shl(1, j)), csum), 3)
                let i := add(64, j)
                let val := and(calldataload(add(wotsPtr, shl(4, i))), N_MASK)
                let chainBase := or(wotsBase, shl(112, i))
                let steps := sub(3, digit)
                for { let s := 0 } lt(s, steps) { s := add(s, 1) } {
                    mstore(0x40, or(chainBase, shl(80, add(digit, s))))
                    mstore(0x56, val)
                    if iszero(staticcall(gas(), 0x02, 0x00, 0x66, 0x80, 0x20)) { revert(0, 0) }
                    val := and(mload(0x80), N_MASK)
                }
                mstore(add(0x100, shl(5, i)), val)
            }

            // T_l: WOTS_pk = SHA-256(seed ‖ zeros ‖ WOTS_PK-ADRSc ‖ tops[0..67])[0..15]
            // Input length = 16 + 48 + 22 + 68·16 = 1174 = 0x496
            mstore(0x40, or(shl(176, 1), shl(144, leafIdx)))
            for { let i := 0 } lt(i, 68) { i := add(i, 1) } {
                mstore(add(0x56, shl(4, i)), mload(add(0x100, shl(5, i))))
            }
            // Output to 0x4A0 (after the input area at 0x00..0x496).
            if iszero(staticcall(gas(), 0x02, 0x00, 0x496, 0x4A0, 0x20)) { revert(0, 0) }
            let wotsPk := and(mload(0x4A0), N_MASK)

            // ──────────────────────── XMSS climb (h' = 22) ────────────────────────
            let authPtr := add(wotsPtr, 1088)   // 68 × 16
            let merkleNode := wotsPk
            let mIdx := leafIdx
            for { let hh := 0 } lt(hh, 22) { hh := add(hh, 1) } {
                let sibling := and(calldataload(add(authPtr, shl(4, hh))), N_MASK)
                let parentIdx := shr(1, mIdx)
                // ADRSc TREE: type=2, kp=0, tree_height=hh+1, tree_index=parentIdx
                mstore(0x40, or(shl(176, 2), or(shl(112, add(hh, 1)), shl(80, parentIdx))))
                switch and(mIdx, 1)
                case 0 { mstore(0x56, merkleNode) mstore(0x66, sibling)    }
                default { mstore(0x56, sibling)    mstore(0x66, merkleNode) }
                if iszero(staticcall(gas(), 0x02, 0x00, 0x76, 0x80, 0x20)) { revert(0, 0) }
                merkleNode := and(mload(0x80), N_MASK)
                mIdx := parentIdx
            }

            valid := eq(merkleNode, root)
            mstore(0x00, valid)
            return(0x00, 0x20)
        }
    }
}
// forgefmt: disable-end
