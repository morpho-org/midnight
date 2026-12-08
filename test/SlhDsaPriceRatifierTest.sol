// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {CollateralParams, Market, Offer} from "../src/interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS} from "../src/libraries/ConstantsLib.sol";
import {MAX_TICK} from "../src/libraries/TickLib.sol";
import {HashLib} from "../src/ratifiers/libraries/HashLib.sol";
import {SlhDsaHashLib} from "../src/ratifiers/libraries/SlhDsaHashLib.sol";
import {SlhDsaPriceRatifier} from "../src/ratifiers/SlhDsaPriceRatifier.sol";
import {ISlhDsaPriceRatifier, EIP712_DOMAIN_TYPEHASH} from "../src/ratifiers/interfaces/ISlhDsaPriceRatifier.sol";
import {SET_IS_ROOT_RATIFIED_SUCCESS} from "../src/ratifiers/interfaces/IRatifiersV1Common.sol";
import {BaseTest, LLTV, LIQUIDATION_CURSOR} from "./BaseTest.sol";
import {ERC20} from "./erc20s/ERC20.sol";
import {Oracle} from "./helpers/Oracle.sol";

/// @dev SLH-DSA signatures cannot be produced on-chain, so the two signature-bound tests below run on vectors generated off-chain.
/// @dev The signed digest depends on the ratifier address (EIP-712 domain separator) and on the ratified root, so the ratifier is etched at a fixed address. RATIFY_SIG and UNRATIFY_SIG ratify an offer that only sets `maker` and `ratifier`, which keeps them independent of anything BaseTest deploys; E2E_SIG necessarily ratifies a real market offer, so the market's tokens and oracle are moved to the fixed addresses LOAN_TOKEN, COLLATERAL_TOKEN and ORACLE.
/// @dev The vectors were generated with https://github.com/nconsigny/SPHINCS-/blob/eef1f889a46c77d45dca013d321e9648fd3eaa7e/signers/sphincsplus-128-24, from the master secret key 0x1111…1111 with opt_rand = 0, over the FIPS 205 external envelope 0x00 ‖ 0x00 ‖ DIGEST.
/// @dev `testDigests` and `testE2EDigest` pin the roots and digests, so that a change to the offer hashing or to the signed struct is reported as a mismatch against a named constant rather than as an opaque invalid signature.
///
/// @dev REGENERATING THE VECTORS. Needed whenever a pinned digest test fails, i.e. when the ratified offer, the EIP-712
/// @dev types, RATIFIER, MAKER, DEADLINE, the chain id, or (for the end-to-end vector) the pinned market addresses or Midnight's address change.
/// @dev
/// @dev   1. Build the C reference signer for this parameter set:
/// @dev        git clone https://github.com/nconsigny/SPHINCS- && cd SPHINCS-/signers/sphincsplus-128-24 && make
/// @dev      It produces ./slhdsa-sha2-128-24, which takes <seed48_hex> <message_hex> [optrand_16B_hex] and prints
/// @dev      pk_seed(16) ‖ pk_root(16) ‖ sig(3856) as one hex line.
/// @dev
/// @dev   2. Get the digests this file expects. Run `forge test --mt "testDigests|testE2EDigest" -vv`; on a mismatch the
/// @dev      assertion prints the value it computed, which is the new digest to sign.
/// @dev
/// @dev   3. Derive the signer's 48-byte seed, sk_seed ‖ sk_prf ‖ pk_seed, from the 32-byte master secret key, using the
/// @dev      upstream JARDIN derivation (script/slh_dsa_sha2_128_24_fast_signer.py, derive_seed_48):
/// @dev        sk_seed = HMAC-SHA512(master_sk, "JARDIN/SLH2128_24/SKSEED")[:16]
/// @dev        sk_prf  = HMAC-SHA512(master_sk, "JARDIN/SLH2128_24/SKPRF" )[:16]
/// @dev        pk_seed = HMAC-SHA512(master_sk, "JARDIN/SLH2128_24/PKSEED")[:16]
/// @dev      For master_sk = 0x1111…1111 (32 bytes of 0x11) that is the seed
/// @dev        0xe7678ccc25f61528cd0d30d2f84b2a22de8305a2fcb697d73434a939c879bebf750e7b30f37700dd14b20a5c647bb936
/// @dev      whose pk_seed ‖ pk_root is SLH_DSA_PUBLIC_KEY below. Keep that key to leave SLH_DSA_PUBLIC_KEY unchanged.
/// @dev
/// @dev   4. Sign each digest under the FIPS 205 external envelope (prepend 0x00 0x00), deterministically (opt_rand = 0):
/// @dev        ./slhdsa-sha2-128-24 <seed48_hex> 0000<digest_hex> 00000000000000000000000000000000
/// @dev      The last 3856 bytes of the output line are the constant to paste. Each run takes minutes, since keygen
/// @dev      walks a 2^22-leaf XMSS tree; the runs are independent, so do them in parallel.
/// @dev
/// @dev The known-answer vector in SlhDsaLibTest is upstream's and never needs regenerating.
contract SlhDsaPriceRatifierTest is BaseTest {
    address internal constant RATIFIER = 0x00000000000000000000000000000000000BA71F;
    address internal constant MAKER = 0x000000000000000000000000000000000000a11c;
    uint256 internal constant DEADLINE = 1000000000;

    /// @dev The SLH-DSA public key: PK.seed (16 bytes) ‖ PK.root (16 bytes).
    bytes32 internal constant SLH_DSA_PUBLIC_KEY = 0x750e7b30f37700dd14b20a5c647bb9363456300211d2a77c26a60804b918738f;
    bytes32 internal constant ROOT = 0x2cb9866b1aa93836c41ac0f58454c6a6a722c859cc236b7c04256c758824c550;

    /// @dev Signs (maker MAKER, root ROOT, height 0, newIsRootRatified true, nonce 0, deadline DEADLINE).
    bytes32 internal constant RATIFY_DIGEST = 0x9106d2b977ac33e0685c8e4cce20bd0898225208be729e26e7046443088018fe;
    bytes internal constant RATIFY_SIG =
        hex"29f5c04e3bb44d9466f8c7bd0c76fdd152d1078335f7ee6e931f30b4bcedb78a03e071849ea3130ca3bd70a78fa4237c2c59634838047000a2951917692923a536f5f654c2e92e0dd399f2d6b53bb169939f8aa4e029b59e146bea75261e09c3789c869d00e7dae1451b5a6b2aac50ab5bbafe56ebe2d9e369bf0cfd6263aec37eb0a01625cbde9a9ab3ad54c353573aad9ecdcb78a233ab09ff4224ea61004bb31e04eaaa5667cc3a99a92ce8979c0c1ec6d56177847c7fe51616738f5e6b68be936fd06fc5c21978ad4bd381c9daf28be83f11572b33fff8a713422be31ec50834c530ffd4e3e346da4d7dc0ca34e4a4ac2a36c3092bc970b7850c623b508a2f0ac8b3a9c72e785a5ac0d5485f1c61fa0e2832b660f1bc06be0840dd3f4d06916c0e65eca45f302408581ea67a07ae88f3fe16ff5ee33497c68c856df1a7434b006aa94dcc365e79892f33fcc5317d9c2d7aa12e338b245d57bd8547070ee87c5887775309c9f93719ed2fd5d8b5b5fcc6cb934790f3511cadf93c0b7697585cf4f0532d9b0a3f3cf1b4b7bf7b65b27fd602ff82264533c4497d02a07c27917046457efafd24d7770e6f79ee3d6b979278bf710e9ba27a9e6b062081181052fc0358a009140ecb59abde173d05f655b77fd70ff0713ae7ca973186426272fdfc24a9ae323e3e5cf5ae45343d7ed885bfaaf810552eca009c8cb9ef7cf2e33477c55c22e8489443494711d84ece9eb5f9064ff1c8e68cf7cbca4f3ec99ce33ad17b9a8539659348d55a276d2c4fc2343fc94558f8c14aba185ed9acd849018c10673c9a289e2cf003e58d866f2eece5c385f03fb46c480e89408756659b3636e72bcd9445d533640627d32e9b171065b0ce3e840b3900cef07d0946cd992794e50aa03ff4b3ab82e69d59b08df13531472a8a714d841c4e6d265e08e052c8b27153b9d7369b59ca72ab4918801fad9eab11b7ae67df3c37a416d93b6f89271e0f9887dd9bfcd5934a9a19dd8a8f86e0d7735737e7034e2c13a9de35dc07bfa2e1816bc9ec6c043d8f76528cc7f26ee226c1ab19df85bc1378872cbce7d48fbf14f8002f4f4631c663ac5a43391c297705eab106a8f88d4cd485f6ee7b11c70042c8376a491ac638d5968031172de3589163d7f89c3b5c7cbafcdd3c3379bcb1f0980f98bfae281ae2f27c109d497aef374550e658585c7c8940339bb47b888290e0f2a4766ae661ac3fb908af76258fc893c00d07a2fb53f014bf5203678164d47e4f66eb944451bdccdef3e02ba7cbb8f78e162c9d0d09c91aa2d83a3aab6630dd1856105d2e2517969f20a894de5aece406165a498d3d4e103f972a114a29efcf98f46e216114ab158769da92450d6235aca83c98a801fd693bef0066e2f9b41464ac921bd8a6f7b9239c6ba82f88a3903e84c44eea88fb4bd4269ea164c1aea6b5c2b590664503ff5e0288e4c77d96b5f9af58e413a8d297ce907d0e7852567789c00e94b3952c87d8449939b9fe2f5dba8d3e98b750a37786b3776d9a4928841b01612894ede51c135e334d1510f7022456fdaff8e8c7f7cfb2906bd45098e5499b9b196882a63f0fef0fdf4364c4637f6113851582d673d1272c9102f9ae3a1269fcadfc98b135ad97a87b20732ded9fb41fbee8777265d21c39796bd887e66b080f034bdbac84ba2b0f0b8b8e06d96741925360033f9104dd41320ea0006ae07a9b899b1cc53de8a924dac5771804f1135aa5495d2e8f21e010d6df16d2e1c8304a25bcb0ee363c07d1918f8e086e21aa74b750ccdd371f7db8bd4e2f0722d111799968d893ae2a2478fad53f8891774ad45508bd066b5e856b288a8cefdbcaca41bfc8cf4ae71379b1c919b1dab2b7a10a39cd3f7ed85e35a2a662e0a19ac4a409b98d008155bf9d8bccd81d066a0555ff2ee6695dfa34a39324d28b92838b8184454e9b47a0cf930dfd174b1c2f1cf3bf1a738755011240d7bf80bd223f311728692b25aed6e30518b03fa9779ae1430f48d4b2df98dfd1176b4dba7c1cad830f06b47aa5f8a3bcd568d03fc731ebe4a976e85d93ceb2c87688e20d8ff6731e2513c5d6a05dc25435d03ee8dd97c392f837f987151c2bb18e13420ea011c9e898e4ba824ad92b376120a0a7f8560776924505e2a4e1b31ec4fd06d80f5804886345fc2c9612f4b983611a6acee09b3fc152b1a35b35dc8b97d4d3134656fed057689efccbd25683d5dc36742e05ba5b94f31c8bb8671b897a36bd1d6f25eb89db189e57f8dae5bf504df46600346e625ed7f664d2340c5bd050ec9f92c72cac5b3a5ef6a48bf3d699a474cd7ec03d603f28b4f9e655ed194f0f461b85ca963b2cab512159a7d182d51c79e0d76de0b9dc4921edc1ef954ddf5a644a7aa63d24b6cb92f9666c0deb4852a0cfe590149446cfcc83b57b30aeb17b170b7c0583252f8ee9cd13b9d393e50b9af40c625e36f136b5f76ea8b87ca115a05c8ff4c5a1488079599f786e4314784b28e75486ad515afc47be16f7b79e478825300d58913bbc29cc6ba1dfbbb374d2e2e464cab33cb4a2a8e0b96ddbaaa8871afc812f7f6098cb4c3923ec65138a88e73a3720cb26aa0c8cc37ee6c0151241d3c06e6534de1ee52ba567814491c0124a86b2f0abce75dcfb85364f24c941f286b1ff887f744cadc8849d2d1d3d6ff7e55cf3949c26bdf49d209d75c28aea0476f10f1c2c0b35481e4d70d86627adfd7112b20a95637233ba91570db5cece1b45fa2781d397587b7ad7a806096cbf953544ceb64df046e6ac5018a21b94931751e509d1a6a71942a167c8c6a5a5bbedbb26c9ad04f08bdc7080ace5838fa859cbb5e71bebde13e860e31c25da037479048bbb8c6af907161cede12cbb604158063cf430d4831f569212b8f2bb9d1395f01f3334bdafe2d286904b799e3102c43aea1c1400c559e881c65269df0ae4767c338cd7656eba2f413591661429d29940357af59315f2a55d45bf794f5d46f1e697e77806c838b897d9cf63a76c5aeabcfd05eb49858cb68b1d2388e597103b82e331392b1a3803bc652c4ae0a8eb549a4f92c77dbc0aaf7927b32e4806d2691ed55d02c07362aa38568f209e25a18cb500eda06cb536ecbb7d77badbadcb35636e001fb5b3d1ae08ce7ce953c074b84c3c4556c92e501c10aeabd71d6633790b9b672fe245dcf56972ba8ca5511bb63274610fea59a6caa2386f2d3f23eefad276d18f9fd8bd3d152f7a84b73ffde650a26e1c9af36fdc89361a417f98adf0f452aced1a2fccbb38f382f8bfa016019ce422ff9a8e9f7f732f727acbc5193f5e700e11140d40188a5edae091eb6a5a4031017e4ccde5bbe8f1d9ddc68e0b568d81400bfc32a6411a847d7eea8cf599ad476e1de72c2ee733e2b2e2cf7fb07c90c18a7175182353849963643d55938091c831d3dd89c6bdb4404a97c51c09c7c4f06510c595e97f3e80e317bc74164a5efd316e93ec7a973ded8e45d3ca223c4e7e628863f515c9097242d40411e9e73ac3935aeddd599b4e8791284f5eb4f09b3abfc1ab8f89a6cb6213f03cdf1de74a38918bcb1b8c8a25a4333f7c9e3a0898db4af45f5e5a848b93dfdf0bd5b124b6c2cea1d44382a58e9ee18af4b903040ac8f64a05866b66f47015b95bfeea215c60dedf72ae358515814a1b304596ce34641dafb1446d38ff1529fee9f90331c6adc326d6a81d5f64c5bf006c482631f01cb1a3738413987466eb14f660032a7b92115db1c50326fabc65beadf00e841225a92ac8ffa8f4bfaab537599f1d66b16dbfee704ff64b7fc909ee6de0c971a14fe85734ad3e0cf9491dbd91e4aebcdcd841b1fa89eba3e398da255ed34ee47e07584f5aa3ad570b775ecf493c31f653c67c13c5b7600fdba24a2fe0c6750e87e104c3a0e573344d85d348913d5c72d39f69032141e6ef1517a7c87cf487cf9ba967c06250611b764d8b6d740e002a29ae4ec69e6643ce27133b15a593f30322ba3ca17408cdf136604b8ba63d458d2e6ab1d919df095bbcb6d7fd70a67f0e17057689069f07f0368f4d716647a8988736f9d2b983e9cfd55ab3bba06781ee9448bbe78e35934b358779a9ba58be1f27e6b5c0609d7e3487f9e6bbae222f9ecd074e0e19aa6e52fafe8f308a2c738b6d6726e1c75897d9b533495804ad18fccf2c45e97f476373cdbc9c2e3c9fff2c6ba151c553bc297d6860cdafa7522c256358fb9e18e8f98132111f347b5e1032776ca9d3e5cf365277334796499d6623fa152a9f54c344021d7b5346bc676226f92db600dbd195a215cfcb87a3ac99529f50175825e3d30ac91e07f272dac030c4aa75bff0a97f1f2e0dbf3db1906c993ba60a1a6a24833ea029a29e823836465a770a4c8ceb5edf8d4ec452aa3980cd14699e9bfb094704ba22af611bf9fbe19748f23b0fc4d235908538e68d560713472fda8a21df939e7b2692ae37d82d6940fb218f1f71549f0ca44101853015055e617c30b0f7d58da7c4e434235188b0874f4900d25d6a84111c1564a3e8960565be2c8b5e13e56685f3a9f9a7860afce831e67ed0e0e6aed1eeffa4fe0b41e1a057ca2f3ef8bb01ada7d2394a15e98bae1433356623fa925e0758a89f0b6a240d90e06809204d421d31af7c5c0b09f0779c3525567e33aa0ff63dd4da95980e3331a0f029be40b98c1e0ab3b1454340de0e041d5e7e861f8effdb3e82f69dd88a86f8746e70ea01e6bcfea91a67f5b6ca14e81854679944dcd670aff25ecfa408ec7a9e3237a608238b19352d55b95969ae5d6b8d96ce2cf81147fa4c03a321aa25b49fc6886c583b025db440edd54020022efe88681ee900f9d38dbd0a0188dbe51269dcb6edbdae2e473ff6ea54fee89a6b473dc7f9158ca56cc84122a45b6d509a2d30530575dd1e9ebab139853e716cd589a8cda00654ec88b0d3f12129095db3b30dd52913cf24895df04ce08e823412c71bfe68703aafd8b23cf7e5170226b58a24feb783d18589f52986a3ad03b4d13eb28bbc6b287ae211fe20dfc583f68f0123d24a9d9773ba67822de9af5dbea78b4e1db5702cae448410c9677f5f7f5b9f85f5b14a0627fb976d89ea3e4d2b2d4bbfad0c66efefccbc09195ce71feedbf0faa3ba047e3d2c81cad0c5e03ebe719208bb82a9cc54dacdb7a70a181bc87ecc20b1de9715a2b6ffd9de2580c6ecdee14922bcf9c893a8d13e1cca7f9c30b6112549f072e7d34068250a0a04684c009ab417f40b9ceb1f991473679dfe73c104b0645a7a30f692a995ce4d6c2bd9719daed1b39a7349adceb70a6e5203f287c04833678a1b395aedc24a5f7e1d92785635a671f3171906565459e3e07951e9c16c0d595547f3a0238a251d04110eeac953e027366fe8a14725a3409cb7ae2363c8cf8bfc47e26699a9f712b1a3ef93d484694019cfef35f5f656d4cd80";

    /// @dev Signs (maker MAKER, root ROOT, height 0, newIsRootRatified false, nonce 1, deadline DEADLINE).
    bytes32 internal constant UNRATIFY_DIGEST = 0x31d3ba3ba6ef3de52163e9ae8d04eb922e9445649e4f818f5bafaef6cd129c2e;
    bytes internal constant UNRATIFY_SIG =
        hex"3845b7741258794c3b44794d71f3330cefa50662850d9324948aca80dc992c5103f1db05a91d03e1c303617c692e5fec40071f5d1c09d5b187a590a798ddfda36011f297bac3a62c697dab66de3d8b066317752e895b3e4d8ffda29c083e589a91eaa30250e7807dda049a47ed1444d93bc571ed9046f9cb7b0dadd7f63c4f110c8e4c1f7d429b08798edc31899f3d2c51c31c120258bd8fa8965d6cea2826fce7e6a7ca603d1b903aa0741087f1b1096ca5e9c6f40d8cf20ade4ded8386d1e4e1285323ed893a676406dc10e3aed81e85edbe9852c15f6687bc3b4d8378d7665fc45c5c452955dbe6c561d38f92fed8a3f82131e9c89c570fb0e36e9ee22ddb86cd16623f6d7faf96017d8d0d74d899d9b005ef47a93fcf0e17229e3076d1e8b5a80800dd758d77f885670e3553e5b36f08d621f0e9e1f590c0ba59d94a7327a67e626da0675c358fdb263a69d3f474f76948c1091544d37a3dd4e22805c90695c69e90ff031a3dde42fa1bb7724155e262cf56b84dce19c25a1b43073594928a98618e703982365155dd0c416c288999e85496a5061a18d86031ae9b28ac4c939f27f138d9659eb662a1477cdd2e3fee77708b13dbbc1ee264437012a7ad80989367bea2a97ead3369ec46546853869cb177c969b432c2bfb6fd5e3fa07c49a965ab6801e2d0a110ca76670b0e5db45efd8e04848d377dce5772a59ea98f68e4eac44809b6b0154061702caff49165712f038943e903e70fd668912aa5bf39c3264f6f015aa335be75a6fc6908bf2446b6cce759fed21f87b4bb9b45acb4e46a5fc91d8894593d442d4516a5fe29f0188b01d6cd35b17254792df1af41c1e9ab42de070616e77d446b4515892f64576fd34bb99d192eb55e5421ae6b27be6bf9141b994bd4ed0ec053d4c00bb3d123dcb8ad9fe9315e17f78fe185601267edfc9a566639b16162c1b2bba9736b69613a7cb88debb6455d12fafafd62ff720fd09695cf5169e8cfb0bca8d88afc536319c20f88b30fecd96825845a4032d39f1421c91bbdbda53fccf79ddbf1d34387ecfc8d2a1af2ddc74fc692f00ebb12a89db194bdfd0ac9b68dd783f7ce53b759c2cc023bfd44144389f4ca8a1d5bb124f0780bb10de98c2191fd2bb84d7cefd40fd0540a15c64b410a0f9bf88e4e6362489ab99d0fbd89a4b03af7418f73d1224d18e93bff7e60805a17ba2483507e85b86f3968273e99b05f2499d3e4183707da37b08d062545a0ada1479ce4a7c6261104203b4686bb2561f458abb3faf947e91baf4d191de101238273ff3eeaffb8f72928e700837bcd4236f78260e73fb117b10eb6d80ef0bcc6c1d2d165c8bfc639177687472c6e0cc74ccce0718e75490e76fc57f7aaa60992904af955b9b4064c9b92a94f97c26e679f4af17af721c31a7ce1735203be3a7737045ec97a1941ccee5eee3ad75026a728f1ecfa7d94a3e8cc6bcf93cc556bfdc94d0b72e870de5d9e344cb9667bd5713165209f589f8b54aa24090bf749aa5160ecb8cadb65b46652b0762d2c0a2dd0959e82d3d8ddf676390fdffe761141cdff3ab3753839a06e71d27fd2928d99337f45b217e647f2dd7043c4d18556b59ff8b044d890935079e7239ad52d58619e5667fe70104acf0d369a9e19a4b98b210dd6c0fe64cd984ff6d4f1ee20d1651c954aff3732e7debda2dadabe69e9a384e60c86fdd10c0fc829d6d5fb6fab1e28ccbef396c4e27e1b13bed65af92a89aa52726a57281bcb07b684f5678272e55c57fcf183e3c935db2609fc1ee94228c5429824e70aefe8d861fd888c005aa61fc1b7149d3ce906fbe3e083ffe121720acce26c8a451b0d4bfddd38e8d3241641d3fcfa846f3a730b67494869e13c3acad37d9f63c531dcc3d0d94ee2edabcc8589ab87dfc62fe26e99432e05094fd32d4d99fb723b1ed60156a93093e652bf5898a26366a74d3e0b34173763afdde8cc28d71085e3e8f22cfe01a333a5770e1eac43d1e89a4f43a88ecd73e0fc72d41acd0af188435106b4af2e628a0dfb33a1aa3f443a6f70807901dc8ca0bdc6404e7dd78b9ad73787ce40616163b32a5ed0a932ccbf339cb0e9a82805609907da8b79874f740f514b72a07b85751d7d23d62f2d0a419b67acd4d4b2cb184bdfa43be11db62b635dc1a644d71c6695003e07911530ebcf6c80250663142fe1c9047a004c4188083b6b7a8cfc0d390a59513b1e8ddba5a154ca90fad023243c89b3467d712aae92f7dac95aadf7251f693030eff55e5dad365dff33b01e0dde2638b971a46b73539c13b5f34032dcf1ce91210c104c905a582dab9cc316f385c21ece2548eabd16aabf8e19c39b97c0bf7093d88f578f3b5087a635ffdeef8395d76e7bef7e2871e0a206598301eefa2cd55574b4c6330a78b1adecb75f2a6f797e432a9b154c02955cc3724b01d7ef54d76f0fd691fea105139ece0be42dae0d14adebec5bdc35e203d4b74bf0ad1adbccf977c6d0fe105640278d4e638f9cbb75be943cadd2f6550406a075b795cf9ae7220206ffa0c33dffe29d514e446a7b2fc5fa7d3e6915d45245e0b45988508d229d954262e5b7be9bf31e8e66b0989c75cc2965ba8544e9819222ebd05a6d43ffc73212a287a85b8c6d11bf135457dc582d792ddfdf85b9f4e68b2d3e297cc34661b674a73b75837c021f6f1291d60c65374707c1aba0efa3aceecb3588d0f6a63bf363ebb2c1eb3d172a02a28ccb80938b72541d23bc0ef90eb856ae66bd89b01626e59a09d6bdbb57077e76275d88b528d23f9bfb497f775b819060dbdaa7e4ef3e1b288ece0ac59fb134f4fa213dbf8c20e4175795a0549b3d3f750b72311fb8609a6c4c59abc5bf052f40c4cd0999a0894fd49a2b45ecedbbb794af908eb81669ed5151ef1762aab6a84dbfe5de95a57d7b23fec9255de1c111bba93b6de4302ac554ea61450631e7dbda4ec2806b5d47e504a63cadc75011a8f02a8596fe5c474bd0979a05564e03412f0ff106b20383807662c72724823778bae45fe80a91ce219f070779d9d3719c30b638dcc911e9aaca99c3d3be4a7014fcfaac2fa0bde4c398e625ca163455b8288e5959a97c6c3d52278d855d590b48c570cd78eaa57b9ac9174e00fd4a7c4f2903ae9dc3fd0afc840b0faa0cd35ccf65c14abb26e2558753294b63651347d3158ac9a3c778765d2c5326689e772489c5adc38a96b358136696a41eadd5154e8d7022501b76b875bb2ebf3dd4842105aa92e2d7365d706536d306bdb3d049d7f760f2621597dc5b9b71a2c02dbdd2bc58e0533abad068eed8435559e3e50d6a4481dc664867208d4b01012f7173b05c4e0d03478cac94d2ec8b072ae28599cdf4c0391b3588bb3a891daf687460dd6087767fdde291ec646eb99dbf6662f0c295f8d8fa29bc2da80aac25ac7ab820d9c12fbbbf605776cb06e1ae9ef4b8482da43e2d619bd27f97c35bd3d8064e070c98d1492c1894d61f3e9330838ba6872e1557819a9e1f9c4b33b5cbf86dc6b247817b0dee2ff3b6e5970271f4db70b4f1eff3ec50928cac030a9a26235958af50efe7b113fa8ed049e81e2cae57b9894730f44e72a21cec88c04a44378e6885961fa6b3e5f4838c35f1924fe459a87e065c6b0be27795081127ae79683d931cdda0a5ad19b72c9ab134b5fa4d82b412e5338ea0c68bf67c8201de64473e0e6fec36e299d580f2af8b196f0a702552f710d966a027eb0b26959bd997bbf2f23fe0bdab426320b69f94edf4c98897abd154c10d9be956a2e615e14cf7520de2ba4d2c079b0b12d917bb8fe9506c358e638c7243cc5e60146afb092f697ad68a2cb0e14a282cd42ae5a2d4a57282cd0a6217976d0107b9d9b3177babaaaf3749b7c30bacbb84b65190d9d71fbbe15fcf88fccd748669f9faee2701f368c03afbeab91118dc04bda43904119ce61e7a759a22d37f7e62cc3536af208022579b5e7c10d9a4284f892652cbc9d2040233e516ad3adfd8877452f3db0b999a80920b55150cf8db1e51e9e90dd67a31427010fda0dc55371f66624c65f2ca2ce1df21a7f9189a1ba74d87cd0f7d7b8ab22dddda5de394b95f05d8f6f4f37c775428422e0014216f90af297be423b8c108898f9de2c52ff428e53bea1c5524644f5cdfbf406ad95094d60fda90f85e8a5920b9eb0f536db47b788cce024d2d1aff710ef05974ea2d40f849d6cf51d38c044bbc0d9254cc808875169e5058e20e72c4497bf0e40c25b443e82aa2042fcb17b74b3af7ab28b92ea471fcb953cec1a4026c359d4e487b5ccca548d2cbfffba90bc5d35286b168b16ffd0319437fb95f2f4a1e715bd6357ef888af6e7f4952899fc3d1d2e5887b50b1c84ae016cecceb722661c023490f6da9131d1a94dd40be49e89d5300c9a55c10b4bf61f162ac566ad020ada7dbf1337dd6d8eac87688c8d136b8761d8e5682b8d007074e15c55347bb7b3ad707a685d7e79587bbf329e1867fd11f745508d2967dd4fbd3dca2b57bc5d4ee90c0ca6e2329697959b0bd076a1b4f52d9b062a8462df36de6213c588c1062cf5966b1c9899acf295575933360339d263b86f0dc5c4c64b361981d24e5704c7ee044e387ebcda71d384407945608fe79da373ccb79f97200e87e0a9c25a29db46e20f9b9fac01fc56f4b77eb2b20bbe0d3e7718dc14b46c6044ed1a9431e9498cdde2274059e4d8cf7eacf523f6c4d516ecf36652ae51f59bfdd325ba019ae2dd026641bad369ae1fc51c08da19f558b057634e8a90ede4922b9aa7bb190040b3c0a648a5d6b47f124a31b40acbfa54e586a7f7c3ca87db8ad4418cabc2d550da95595b48058ec90d5a88af659db119cab9a56466af3fc4ef6d0e96dc00d09d5edc30b585be4b407752bc12ed4e9a450558eecc55486fd2c93050431697304df23bed5bd69304f421a25895c9352b2b26f9d0418f0442949cab5f1d1217a30736c9b9620fe1b295967025283c20d68a1604ed0476774a8205ed3b6d21b7ff871d0c1f578c1a8fa9907003edb9232ffe008c0cd79a8ffaf4d020f0c1a7f29c520f4015e94031ebe795c8cd2b9e94d119e610a0ce2a2e1eb84f0b6915910e9f39446ce85ebb68047ddc009b4241c0ae7179235f0e6ca7b043ad557c8af7596a97807cdd74e5fd26839f9df106ce48f7da0eda3f729e137f7368f22c31784cda9e59f3af0c0477ce033c3fc7950c4c8ccfcbe4c926f6f8350db442b71f49d48da0e12611589bb7c6f189209e6f532dfc9c7194d8c1f65e70d5d502afeffdc1a66693f7d53e82232c2db862568341b66794f51fcadc6b24f6357756876be0e43b3bb8f52b84dad4de8de91e22f5a4a51e9c16c0d595547f3a0238a251d04110eeac953e027366fe8a14725a3409cb7ae2363c8cf8bfc47e26699a9f712b1a3ef93d484694019cfef35f5f656d4cd80";

    /// @dev Signs (maker `lender`, root MARKET_ROOT, height 0, newIsRootRatified true, nonce 0, deadline DEADLINE),
    /// @dev where MARKET_ROOT is the single-leaf tree of makeOffer(lender). Unlike the vectors above, this one commits
    /// @dev to the market's addresses; testE2EDigest pins MARKET_ROOT so that a change shows up as a root mismatch
    /// @dev rather than as an invalid signature.
    bytes32 internal constant MARKET_ROOT = 0xc42ee4c3d50b9eee265065403c31068cac94386a0e60529a62a04eda75668477;
    bytes32 internal constant E2E_DIGEST = 0x32179f6d5492692787377010bc7704ca4b2bbbf365a8aec39fb432dd7bd2cbd7;
    bytes internal constant E2E_SIG =
        hex"0bde8058945fefc55fe0177245deeca05b6deb66bc8439a4037fbfddd34616947482416b120ea69206155747945629921dc887f2c268b92cb644fd86643ad43b5e0c5dbed09d70cb4f960dcd7799c1fc7ce4e9bec1b1bfc362bc44861343327d988baf25ba2b4dd63159be2c18ff69a427a9fd067516da3f4a79d5c7f3d5f14ad76c9869d4e3fdb192f8180cbc3c0fbd0f59bdc7e8d8048e460705bc4299bccffea61b71aa37523c98e9ae21ecbc6d7d3921badac259216c87ad2b2d10337e2664f40afb81c80fc6b713854a4f09334af84af777ac02f44680140b447044285f57853ed244d783ada2c6cf36aaf015d6565dce0ece0586317a58e7757f5ed1519010373b5218f8c14c19ef35d0b1ef8fd400ccb53a57b0ba35bd8687b085fc711a7e61dd47c4c25a971562426c03f0f0d8faa32b57074b3d54b410b0d637a58181180d09d298ff53ca2284df48f024bd412369fa1a4ea7507706a9e69c36310ec9d2742d458fe551e79cb932d83cdd263b9dd17b712a4998487e154e15379609b704e10732df85eccae9bff0906b653be25e9c3b8c1d55d507625b4ef4f0abdf6926f8a31553d244c652cd9e09dd12722e512609c47a067a7c1f5202b6f96df1b2684e1ce51b7c6b5b8731e97f058c83add1b378e259bada30ec20984ae948f055d3e63575ced3bdfc2da1ba64b972df0c6a7b622c45091995d82638e9eede5cb3a3d564b5619d80a28e600c967aed5c7b469160e3969444c7647fb560b0b6f32fc1d166b124746096a0b12a623b99f0753b4cb96b4a817e0e9ae5379aed30a55a0b6dc61600f9aa7e543d90d75cddaee0dcbdcd62cfb6cb1daa88b22b36559affc68d90b7a4cfab1f718e77e76332c577a1a9e89adae327f2d692a993aa306c6ec90ab1e3ac1864e394b13c822728bc497be0e1fa5274edbb2b823b717d5a105fb9aebfa52735f0e935aa169604e683f33e0ada72873aa6e661e977715e805a6a042c45b91c07029621a61ea1682880159bf5e5ccdce5ad1f30743286ea7aecfd832e8cdb07a8cadb93e8f04117097ff54584376215a064f2a62d845b150bb7a1a2c41e16a051efb7ab732b0a94f00aa4850a3f3705c1c074264292d18dd2236e07522efc6385ec5b3b3c39a4f33cbf8629c71eec97e29154b623d50f2ae6ceaf044a45eef1150211314ad6ab545a91b24a26ea159b18b9f83cf955381d72c90e038e3e56a331f12292ffdb261ef82a6a74978bbf7a5f776b557a5a486faa9d85d45b3b2bbc7a14334deecca1c3c4186a815e7a8e0e846e23d738f5f8fa0e6827dee742c85729f10fd51d4541c63955d20abd4f7ec90dfba4247a113eabde39700f26a032410ddcd8bae1899800450a03704c6d0c64d792ce96d401162f668fdd84c7cc4de4410d452ac0c6af398ef2ba608f92e56ce6957ad0f08fc4c6ba5f57425378314dcec4e9cd184edb1c46565d0743c72e42052dcde72a82520944de1eef4b013c326812aa3bc651f001a0ace2d712bf4dc1992b9ca0169fd047f756bc12a6d4bec10af3806890c6ca2a90dc2622d2d5d10c738ed39ac22d40bd084f2901fdb9fd4cfd73be1f6aa0fd93bf7d73e958a2118db740a960ac7ae530923f688982320dbe5a535cf054a4f5ab73b5e6792cc2491cd524f66a5a36ba32ff3c813d3bee8d1cb477a976476c42b2cf09e3a199b4ca10ed0e7545f7d6ed72e1a041742ad490b7453d4776fdf84d8a0160dfdf54454175123be77a6ae1cf000bd7e9382d6c9d0ef52e7115baccb4169eaab3ee921a561e9a91c36b7cbc549424b9d092668441e9692b66ef6f7d09a9352dcdfc908c3d270b7ea6f23267d42f4fddd533b2a118e7de3f9a26adc37a050ed9e5288b63a4e44df71b350a4af10b91b01f09e3407e54d66c937013467e43364f9d10ad112772bd22e5a5f77cdf207e1d3f1e3a45be0d183295f8531cd9d533855535a96e0cf4a07b3aea7a902c242ebfca67d15421e6e9ede9d104a93cdada748842e5f1ee6d8030d1b5f9b4bbd7c7308e341747b534cc397a9149d7a264116eccb4c375debfc05cbbfe838f08386f788a859a554802672e7e68402009251094c60e4744e2da4c8ede42198f3ed81c4219a9fc5e46e08365c820623b81ccf57c5e9e57910c7547b4ca8ed1fb26df81efe2b9175297691bd00aa1486723493a2282751a0214198296296dd743dcaec70067236cc9660baee6a35c532eaf7a023157fb9c78fde4a4868e4e3c12b1531203535b1306bfdd9ce38721fad11439bec6a6b565889b9cced9cb6ab0df270706439028548085218cca9c06af91e6f0dc139b113272fe10da369047cad786a99627a6b86c13e8ed8a7bcb3028b1350c72f467c85e89a8c9299d007dd461dc6b90b1f739dc28569e32c6e4b344cbf3a3a2b5e4732f51a86bfd7b74d6c50a57d7dcaaaae29d0b2dc222f6f3a4d43df618987acb5c2ebeeb9305425e4602abcb306c9e3315280c9f5dfc89f0599eb5866e689825d199043501a32cd94795b8a3c4e3e3bbe0e9c3a2a16b8b48802746c3e61fc85fab183aa8b2ff8dafb67e33a33fb466f1469bae4c151ab12fe03fbc6d498a4cec7213f15a0705d7cf8be6b27a6333770d89e132e019a625db239c4be1c1414d2eed20b653b5e1938516ad904f23870c2fb630a5828852dee6f15f3ce320b97792848974aafe578949b454456ac36f97e9532a3482212cc6741aae878840c811109c4ce8808d77fdf85d1867b865d95660bd76bbde5961445fea7d160c65cfbc41bf2d8d870dce8839dbdf023587325e3e0963bb1c8b724536b240a15dad63216e2781037167712ee008bb3547318653ce1e7415087dbcd5fc1436a724547474cfd0c61bd83edfe0861604ca748fc54977347cac7a16c7582e3162e29b91b1a03657125f41e66ee6fd6050a8e40b3014fa4d5d5863ae62c85a1c963f357a519a625c7709c454dfe5ca98436e4787c32111f8fbd2b5514b9a26a7c53e229cb0f5f94d115d006d82dd0ec4037b3093cd078b88c1fcbd3129d933e3aa3d14eb39c55a54573af91ee6c401d01e2c9b972c3ce78c2d05959af4b08f0c96df0be309d88c20dccf9e23ee9a67c5caf47c5bec2b6edd557849ce6efcf0d0d6b8873997fb7ca3976a1ac3338e9ea9fc47b1474d492213f9947d5efac59a925c0c7f80b4631cb19c0ce00989f9227d3abd91b3de55a4336f9b8ad8c85f751b22a3ea6394d33906ae8a1f5d4e54e531faffa33bd0123c3591ce2840de8fd6592bd9edc51d19ca58de9a1c630c007c8c2cd6edc05567b6f9f7b177eb29a78170ef4ca09be33432cb1988d805b826db2fd144aff032d6d292db766e238fa94415afe3c23627e2a3ce810f3d9a6cf1863ae82c2bf3c869a699a353413adb73aaa7e1c938009797f9e2e72577dba6d8b60f58a9108121eaf119e75e23ce84abdbcebe5e42a70a2f3388d50410188c3121fcec267a032b89b498aebe19de6c160e7a6007357d7133a59ae58f114519b3172145a726eff6ee583eae425ecda7f901e10d9507e9e061a7fdc76982db8d0f1c2017423441f94cd61a68d94ced3ff6929800f5a0270b8b9a3f1bfb6714908aab42358f2169cf8b2cdf3435a1f2909e89ee3322533d3d6c81e227ab2a34db98aa6c83c25d55642b9d6f00c1a03d9cd89fc30b8f266dbd06770556d13412884db6f30b5013903931f375c283c08a123225806859e64ce8ede758ae7a3529d83f8c44b9a40f6d478da2fc7473d37c59f45216b81c772676d955399f3dae9b9ac40dc9f9f7afabf4799927abff78cf8da8a0aee618281fc2b95ae293c26c1a5f1bcecd893bf1961cd56ef35a7a0025a76a72363b48261c030cb96f76c23f21606e8e76df19216ee8e1e60d3d6346902ad6d1564f56903fe4a11277c7319921198ac17678332a256df24cf474c3032ee27a0d75bb8ef36e01253535bc554c9f7c5e8a1957d1d66fa01eb655b8d9da4472fa3825110a37a53d9379afcac9a80b4a2ad4067c40ada68522bf2fd1060628cfbe25af8373a9be7be4338061e84f9f3d95c9a8ff5cac684b52cd83411b9f446ef9e974ce81cdd555c924ef4e36728cbabe86dd3e31d9eba4800ec61f07e1c14ac55dc3c64ede72c0f8fa4cb6ca13bc6fd30059b3a47f4446282314f30d933d5f8cac4ce77c5aaea25775429390e1bd90b4a4a5087d3b20d07933489851359410d627cd6ffad980077598be87e6c1d08622264cb13d914a602e90efe2bbd52e927e650a81dac9cc1181bc19b47e673aed2786ef02871e9ecbbcc98944fa14b6c77aebd2a2ca5644327d0774f5a0482b44870986b9209cfa045336f33e4b75fb644039a6e5c95610ac68a4b07ffccede38d00de7bdc65987ee8a97bd703d23a0ff8cfc63abcb80140c0e07d689f5d270b5a0812c389fc6bccf3b503caf261f9459bfc68e714a980213b1f222d3576f0af723c3a978cba0012b2265b1e1b281d57a70dfe7bc9128cd8462a1f9f075f0371a930ee7a4861ccd141d0d651856e40915115dacad380db540528d35e95d750d5e3a8f9b96244276e8833c961276930b6cf5e9340a4d5be9669a31b2f404d3b8af77b8e38ff492599dbe4b550bfb832e3963242c867ee586f3ab88b93ae1872e7c46547bd210512481a7bf824bec3a0bc1b6c67eb9c6cd61cb5948bb377e37c9fdd9c23633253d3f3ce35eb0cbfbd7db609d9dd7e52d67f8bddaa6e7278272a54a74fd5a85febe3789ef6b91c24213bc2159b27a52a65eb97fac7eb40150629d9b6147b6dd82420bd40110338b28646a07515a058e43647e6db4f5760107360e4a12fb6c78be508195e0cd1df8685375f26f03f18fffca47e5cb537d1d1d3109a1ea7ce70b1ff6d4b1033211227b0387a606da0000262c6dfcdae54738acec9fa00bc68b30afa0e38aaa049e7fc407e6e1260ad26ac9d8822f4e9d3d950ed680398a932deae7d13d64851f4b4b29b0686a3eb1c101779784774380975f16f8f4d5c9405e89b94277820c17a9f52075408a1553aad5257bef967927dbb0c31ed9d10136e43352b46d530105b1dce0ed3c1252a3fbce3e951e6fe0ac5d772a5e487036ca364419c0d5a9cc2fad9ed44eda55281e7c2b5100df8be8d59e97d9ce5cd2377bfa47c4c211ffa021452a935913ec93c465132a084e94083c8feeb9861bcc23624584b42fda57846e6ca6c9c008dfd2528f76eaa5d7291057396eb0aff8981de7a03ef099b674f85f628fcabac36aad470e50cb41f0b092add5f904d166e7303a7ebdce70600126b5cc65af0cd8569a032b9d26cbb75aa442cb73928e872d7d90200c194b6296d114877aee4ed5c9e48888e135498ed79fbb81913997544f69d0779d1cb97554e28119d5bab5553f8b0729e402dbe50c5e17639636b60e64cbb7a96721f488b18ee8c917f7c3378ac85cf18b92b79ee13b";

    /// @dev Where the market's contracts are moved, so that MARKET_ROOT does not depend on how many contracts the
    /// @dev compiled setUp creates before them: solc and solar differ. These are the addresses solc happens to give.
    address internal constant LOAN_TOKEN = 0xc7183455a4C133Ae270771860664b6B7ec320bB1;
    address internal constant COLLATERAL_TOKEN = 0xa0Cb889707d426A7A386870A03bc70d1b0697598;
    address internal constant ORACLE = 0xA4AD4f68d0b91CFD19687c881e50f3A00242828c;

    SlhDsaPriceRatifier internal ratifier;

    function setUp() public override {
        super.setUp();

        loanToken = ERC20(moveTo(address(loanToken), LOAN_TOKEN));
        collateralToken1 = ERC20(moveTo(address(collateralToken1), COLLATERAL_TOKEN));
        oracle1 = Oracle(moveTo(address(oracle1), ORACLE));

        SlhDsaPriceRatifier deployed = new SlhDsaPriceRatifier(address(midnight));
        vm.etch(RATIFIER, address(deployed).code);
        ratifier = SlhDsaPriceRatifier(RATIFIER);

        vm.prank(MAKER);
        ratifier.setIsSlhDsaPublicKeyAuthorized(MAKER, SLH_DSA_PUBLIC_KEY, true);
    }

    /// @dev Copies the code and storage of `from` to `to`, unless they are already the same address.
    function moveTo(address from, address to) internal returns (address) {
        if (from != to) {
            vm.etch(to, from.code);
            vm.copyStorage(from, to);
        }
        return to;
    }

    /// @dev The offer the pinned signatures ratify: ROOT is its single-leaf tree root.
    function ratifiedOffer() internal pure returns (Offer memory offer) {
        offer.maker = MAKER;
        offer.ratifier = RATIFIER;
    }

    /// @dev A full market offer, for the paths that do not depend on a pinned signature.
    function makeOffer(address maker) internal view returns (Offer memory offer) {
        Market memory market;
        market.loanToken = address(loanToken);
        market.chainId = block.chainid;
        market.midnight = address(midnight);
        market.maturity = vm.getBlockTimestamp() + 100;
        market.collateralParams = new CollateralParams[](1);
        market.collateralParams[0] = CollateralParams({
            token: address(collateralToken1),
            lltv: LLTV,
            liquidationCursor: LIQUIDATION_CURSOR,
            oracle: address(oracle1)
        });

        offer.market = market;
        offer.buy = true;
        offer.maker = maker;
        offer.ratifier = RATIFIER;
        offer.maxUnits = type(uint128).max;
        offer.expiry = vm.getBlockTimestamp() + 200;
        offer.tick = MAX_TICK;
    }

    function singleLeafData(bytes32 root, address allowedTaker) internal pure returns (bytes memory) {
        return abi.encode(root, uint256(0), new bytes32[](0), allowedTaker);
    }

    /// CONSTANTS ///

    function testImmutables() public view {
        assertEq(ratifier.MIDNIGHT(), address(midnight));
    }

    function testDomainSeparator() public view {
        bytes32 expected = vm.eip712HashStruct(
            "EIP712Domain(uint256 chainId,address verifyingContract)", abi.encode(block.chainid, RATIFIER)
        );
        assertEq(ratifier.DOMAIN_SEPARATOR(), expected);
    }

    function testDigests() public view {
        assertEq(SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(ratifiedOffer(), address(0)), ROOT);
        assertEq(ratifyDigest(MAKER, ROOT, 0, true, 0, DEADLINE), RATIFY_DIGEST);
        assertEq(ratifyDigest(MAKER, ROOT, 0, false, 1, DEADLINE), UNRATIFY_DIGEST);
    }

    function testE2EDigest() public view {
        assertEq(SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(makeOffer(lender), address(0)), MARKET_ROOT);
        assertEq(ratifyDigest(lender, MARKET_ROOT, 0, true, 0, DEADLINE), E2E_DIGEST);
    }

    function ratifyDigest(
        address maker,
        bytes32 root,
        uint256 height,
        bool newIsRootRatified,
        uint128 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32 hashStruct = keccak256(
            abi.encode(
                SlhDsaHashLib.slhDsaPriceRatifierOfferTreeTypeHash(height),
                maker,
                root,
                newIsRootRatified,
                nonce,
                deadline
            )
        );
        return keccak256(bytes.concat("\x19\x01", ratifier.DOMAIN_SEPARATOR(), hashStruct));
    }

    /// setIsSlhDsaPublicKeyAuthorized ///

    function testSetIsSlhDsaPublicKeyAuthorizedMaker() public {
        vm.expectEmit();
        emit ISlhDsaPriceRatifier.SetIsSlhDsaPublicKeyAuthorized(MAKER, MAKER, keccak256("key"), true);
        vm.prank(MAKER);
        ratifier.setIsSlhDsaPublicKeyAuthorized(MAKER, keccak256("key"), true);

        assertTrue(ratifier.isSlhDsaPublicKeyAuthorized(MAKER, keccak256("key")));
    }

    function testSetIsSlhDsaPublicKeyAuthorizedOnBehalf() public {
        vm.prank(MAKER);
        midnight.setIsAuthorized(borrower, true, MAKER);

        vm.prank(borrower);
        ratifier.setIsSlhDsaPublicKeyAuthorized(MAKER, keccak256("key"), true);

        assertTrue(ratifier.isSlhDsaPublicKeyAuthorized(MAKER, keccak256("key")));
    }

    function testSetIsSlhDsaPublicKeyAuthorizedUnauthorizedOnBehalf() public {
        vm.prank(borrower);
        vm.expectRevert(ISlhDsaPriceRatifier.Unauthorized.selector);
        ratifier.setIsSlhDsaPublicKeyAuthorized(MAKER, keccak256("key"), true);
    }

    /// setIsRootRatified ///

    function testSetIsRootRatifiedMaker() public {
        bytes32 root = keccak256("root");

        vm.expectEmit();
        emit ISlhDsaPriceRatifier.SetIsRootRatified(lender, lender, root, true);

        vm.prank(lender);
        assertEq(ratifier.setIsRootRatified(lender, root, true), SET_IS_ROOT_RATIFIED_SUCCESS);

        assertTrue(ratifier.isRootRatified(lender, root));
    }

    function testSetIsRootRatifiedUnauthorizedOnBehalf() public {
        vm.prank(borrower);
        vm.expectRevert(ISlhDsaPriceRatifier.Unauthorized.selector);
        ratifier.setIsRootRatified(lender, keccak256("root"), true);
    }

    function testIsRatifiedAuthorizedSetterCanRatifyOnBehalf() public {
        Offer memory offer = makeOffer(lender);
        bytes32 root = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, address(0));

        vm.prank(lender);
        midnight.setIsAuthorized(borrower, true, lender);

        vm.prank(borrower);
        ratifier.setIsRootRatified(lender, root, true);

        vm.prank(address(midnight));
        assertEq(ratifier.isRatified(offer, singleLeafData(root, address(0)), address(0)), CALLBACK_SUCCESS);
    }

    function testTakeAuthorizedSetterCanRatifyOnBehalf() public {
        Offer memory offer = makeOffer(lender);
        bytes32 root = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, address(0));

        vm.prank(lender);
        midnight.setIsAuthorized(RATIFIER, true, lender);
        vm.prank(lender);
        midnight.setIsAuthorized(borrower, true, lender);

        vm.prank(borrower);
        ratifier.setIsRootRatified(lender, root, true);

        vm.prank(borrower);
        midnight.take(offer, singleLeafData(root, address(0)), 0, borrower, borrower, address(0), hex"");
    }

    /// isRatified ///

    function testIsRatifiedNotRatified() public {
        Offer memory offer = makeOffer(lender);
        bytes32 root = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, address(0));

        vm.prank(address(midnight));
        vm.expectRevert(ISlhDsaPriceRatifier.NotRatified.selector);
        ratifier.isRatified(offer, singleLeafData(root, address(0)), address(0));
    }

    function testIsRatifiedUsesLeafIndex() public {
        Offer memory leftOffer = makeOffer(lender);
        Offer memory rightOffer = makeOffer(lender);
        rightOffer.expiry += 1;

        bytes32 leftHash = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(leftOffer, address(0));
        bytes32 root = HashLib.hashNode(leftHash, SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(rightOffer, address(0)));
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leftHash;

        vm.prank(lender);
        ratifier.setIsRootRatified(lender, root, true);

        vm.prank(address(midnight));
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidProof.selector);
        ratifier.isRatified(rightOffer, abi.encode(root, uint256(0), proof, address(0)), address(0));

        vm.prank(address(midnight));
        assertEq(
            ratifier.isRatified(rightOffer, abi.encode(root, uint256(1), proof, address(0)), address(0)),
            CALLBACK_SUCCESS
        );
    }

    function testAllowedTaker() public {
        Offer memory offer = makeOffer(lender);
        address allowedTaker = borrower;

        bytes32 root = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, allowedTaker);
        vm.prank(lender);
        ratifier.setIsRootRatified(lender, root, true);

        bytes memory data = singleLeafData(root, allowedTaker);

        vm.prank(address(midnight));
        vm.expectRevert(ISlhDsaPriceRatifier.UnauthorizedTaker.selector);
        ratifier.isRatified(offer, data, otherBorrower);

        vm.prank(address(midnight));
        assertEq(ratifier.isRatified(offer, data, allowedTaker), CALLBACK_SUCCESS);

        // Being authorized by `allowedTaker` is not enough: the taker itself must be `allowedTaker`.
        vm.prank(allowedTaker);
        midnight.setIsAuthorized(otherBorrower, true, allowedTaker);

        vm.prank(address(midnight));
        vm.expectRevert(ISlhDsaPriceRatifier.UnauthorizedTaker.selector);
        ratifier.isRatified(offer, data, otherBorrower);
    }

    function testTamperedAllowedTakerInRatifierData() public {
        Offer memory offer = makeOffer(lender);
        address allowedTaker = borrower;

        bytes32 root = SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, allowedTaker);
        vm.prank(lender);
        ratifier.setIsRootRatified(lender, root, true);

        vm.prank(address(midnight));
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidProof.selector);
        ratifier.isRatified(offer, singleLeafData(root, address(0)), otherBorrower);

        vm.prank(address(midnight));
        assertEq(ratifier.isRatified(offer, singleLeafData(root, allowedTaker), allowedTaker), CALLBACK_SUCCESS);
    }

    /// setIsRootRatifiedWithSig ///

    function ratifyWithSig() internal returns (bytes32) {
        vm.prank(MAKER);
        return ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);
    }

    function testSetIsRootRatifiedWithSig() public {
        vm.expectEmit();
        emit ISlhDsaPriceRatifier.SetIsRootRatifiedWithSig(MAKER, SLH_DSA_PUBLIC_KEY, MAKER, ROOT, 0, true, 0, 0);

        assertEq(ratifyWithSig(), SET_IS_ROOT_RATIFIED_SUCCESS);

        assertTrue(ratifier.isRootRatified(MAKER, ROOT));
        assertEq(ratifier.rootNonce(MAKER, ROOT), 1);

        vm.prank(address(midnight));
        assertEq(ratifier.isRatified(ratifiedOffer(), singleLeafData(ROOT, address(0)), address(0)), CALLBACK_SUCCESS);
    }

    function testSetIsRootRatifiedWithSigAuthorizedCaller() public {
        vm.prank(MAKER);
        midnight.setIsAuthorized(borrower, true, MAKER);

        vm.prank(borrower);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        assertTrue(ratifier.isRootRatified(MAKER, ROOT));
    }

    function testSetIsRootRatifiedWithSigUnauthorizedCaller() public {
        vm.prank(borrower);
        vm.expectRevert(ISlhDsaPriceRatifier.Unauthorized.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);
    }

    function testSetIsRootRatifiedWithSigUnauthorizedSlhDsaPublicKey() public {
        vm.prank(MAKER);
        ratifier.setIsSlhDsaPublicKeyAuthorized(MAKER, SLH_DSA_PUBLIC_KEY, false);

        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.Unauthorized.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);
    }

    function testSetIsRootRatifiedWithSigDeadlineExpired() public {
        vm.warp(DEADLINE + 1);

        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.DeadlineExpired.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);
    }

    function testSetIsRootRatifiedWithSigNonceTooHigh() public {
        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidNonce.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, false, 1, DEADLINE, SLH_DSA_PUBLIC_KEY, UNRATIFY_SIG);
    }

    /// @dev Replaying a consumed signature is a no-op while the status it carries still holds, so that a bundle carrying it twice does not revert.
    function testSetIsRootRatifiedWithSigReplayNoOp() public {
        ratifyWithSig();
        assertEq(ratifier.rootNonce(MAKER, ROOT), 1);

        ratifyWithSig();
        assertTrue(ratifier.isRootRatified(MAKER, ROOT));
        assertEq(ratifier.rootNonce(MAKER, ROOT), 1, "nonce must not advance twice");
    }

    /// @dev But a consumed signature cannot resurrect a status the maker has since changed.
    function testSetIsRootRatifiedWithSigReplayAfterStatusChange() public {
        ratifyWithSig();

        vm.prank(MAKER);
        ratifier.setIsRootRatified(MAKER, ROOT, false);

        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.RatifiedStatusChanged.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        assertFalse(ratifier.isRootRatified(MAKER, ROOT));
    }

    function testSetIsRootRatifiedWithSigCanUnratify() public {
        ratifyWithSig();

        vm.prank(MAKER);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, false, 1, DEADLINE, SLH_DSA_PUBLIC_KEY, UNRATIFY_SIG);

        assertFalse(ratifier.isRootRatified(MAKER, ROOT));
        assertEq(ratifier.rootNonce(MAKER, ROOT), 2);
    }

    /// @dev Every field of the signed struct is committed to. Unlike PriceRatifierV1, where tampering recovers an unrelated signer and surfaces as Unauthorized, the SLH-DSA public key is explicit here so tampering surfaces as InvalidSignature.
    function testSetIsRootRatifiedWithSigRejectsTampering() public {
        // The maker is committed to, so authorize the SLH-DSA public key for `lender` to reach the signature check.
        vm.prank(lender);
        ratifier.setIsSlhDsaPublicKeyAuthorized(lender, SLH_DSA_PUBLIC_KEY, true);
        vm.prank(lender);
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(lender, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        vm.startPrank(MAKER);

        // Wrong root.
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(
            MAKER, keccak256("other"), 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG
        );

        // Wrong height.
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 1, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        // Wrong status.
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, false, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        // Wrong nonce, checked after the signature so it does not surface as InvalidNonce.
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 1, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        // Wrong deadline.
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE + 1, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);

        vm.stopPrank();

        assertFalse(ratifier.isRootRatified(MAKER, ROOT));
        assertEq(ratifier.rootNonce(MAKER, ROOT), 0);
    }

    function testSetIsRootRatifiedWithSigTamperedSignature(uint256 index) public {
        index = bound(index, 0, RATIFY_SIG.length - 1);
        bytes memory sig = RATIFY_SIG;
        sig[index] = bytes1(uint8(sig[index]) ^ 0xff);

        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, sig);
    }

    /// @dev A stale nonce does not skip the signature check.
    function testSetIsRootRatifiedWithSigStaleNonceChecksSignature() public {
        ratifyWithSig();

        vm.prank(MAKER);
        vm.expectRevert(ISlhDsaPriceRatifier.InvalidSignature.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, UNRATIFY_SIG);

        assertTrue(ratifier.isRootRatified(MAKER, ROOT));
        assertEq(ratifier.rootNonce(MAKER, ROOT), 1);
    }

    function testSetIsRootRatifiedWithSigHeightTooHigh() public {
        vm.prank(MAKER);
        vm.expectRevert(HashLib.TreeTooHigh.selector);
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 21, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, RATIFY_SIG);
    }

    function testSetIsRootRatifiedWithSigWrongSignatureLength(uint256 length) public {
        length = bound(length, 0, 4096);
        vm.assume(length != 3856);

        vm.prank(MAKER);
        vm.expectRevert("Invalid sig length");
        ratifier.setIsRootRatifiedWithSig(MAKER, ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, new bytes(length));
    }

    /// @dev The whole path in one go: an SLH-DSA signature ratifies a tree of real offers, and Midnight then settles a
    /// @dev take against one of them. Nothing else joins the signature to Midnight, so this is the test that would
    /// @dev catch a ratification that verifies but that Midnight will not accept.
    function testSetIsRootRatifiedWithSigThenTake() public {
        Offer memory offer = makeOffer(lender);
        assertEq(SlhDsaHashLib.hashSlhDsaPriceRatifierOffer(offer, address(0)), MARKET_ROOT);

        vm.prank(lender);
        ratifier.setIsSlhDsaPublicKeyAuthorized(lender, SLH_DSA_PUBLIC_KEY, true);
        vm.prank(lender);
        midnight.setIsAuthorized(RATIFIER, true, lender);
        vm.prank(lender);
        midnight.setIsAuthorized(borrower, true, lender);

        vm.prank(lender);
        assertEq(
            ratifier.setIsRootRatifiedWithSig(lender, MARKET_ROOT, 0, true, 0, DEADLINE, SLH_DSA_PUBLIC_KEY, E2E_SIG),
            SET_IS_ROOT_RATIFIED_SUCCESS
        );
        assertTrue(ratifier.isRootRatified(lender, MARKET_ROOT));

        vm.prank(borrower);
        midnight.take(offer, singleLeafData(MARKET_ROOT, address(0)), 0, borrower, borrower, address(0), hex"");
    }
}
