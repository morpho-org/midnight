// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.34;

import {MarketParams} from "../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {Market} from "../../interfaces/IMidnight.sol";
import {CALLBACK_SUCCESS} from "../../libraries/ConstantsLib.sol";
import {BlueBuyCallbackBase} from "./BlueBuyCallbackBase.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";

/// @dev A Midnight buy callback that funds fills directly from a Blue position in the loan token.
contract BlueBuyCallback is BlueBuyCallbackBase {
    constructor(address _owner, address _midnight, address _blue) BlueBuyCallbackBase(_owner, _midnight, _blue) {}

    /// @dev Reverts if the callback's position or the Blue market liquidity is too small.
    function onBuy(
        bytes32,
        Market memory market,
        uint256 buyerAssets,
        uint256,
        uint256,
        address buyer,
        bytes memory data
    ) external returns (bytes32) {
        _checkBuyer(buyer);
        MarketParams memory marketParams = abi.decode(data, (MarketParams));
        require(marketParams.loanToken == market.loanToken, InconsistentLoanToken());

        _withdrawFromBlue(marketParams, buyerAssets);
        ERC20Lib.safeApprove(market.loanToken, MIDNIGHT, buyerAssets);

        return CALLBACK_SUCCESS;
    }

    /// @dev Max buyerAssets amount that the callback can handle based on Blue position and liquidity.
    /// @dev Ignores static constraints such as a wrong loan token or owner. Reverts if data is not well formed.
    function buyerAssetsBound(bytes32, Market memory, address, bytes memory data) external view returns (uint256) {
        return _blueAssetsBound(abi.decode(data, (MarketParams)));
    }
}
