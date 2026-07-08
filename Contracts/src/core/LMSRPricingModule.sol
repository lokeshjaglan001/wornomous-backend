// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IPricingModule} from "../interfaces/IPricingModule.sol";
import {LMSRMath} from "../libraries/LMSRMath.sol";

/// @title LMSRPricingModule
/// @notice Thin, stateless `IPricingModule` wrapper over `LMSRMath`. Deployed once and shared by
///         every LMSR-priced market (no per-market state lives here — `marketId` is accepted for
///         interface symmetry with future stateful modules but unused by LMSR).
contract LMSRPricingModule is IPricingModule {
    function getPrice(bytes32, uint8 outcome, uint256[] calldata quantities, uint256 liquidityParam)
        external
        pure
        returns (uint256)
    {
        return LMSRMath.price(quantities, outcome, liquidityParam);
    }

    function getCostOfTrade(
        bytes32,
        uint256[] calldata quantitiesBefore,
        uint256[] calldata quantitiesAfter,
        uint256 liquidityParam
    ) external pure returns (int256) {
        return LMSRMath.costOfTrade(quantitiesBefore, quantitiesAfter, liquidityParam);
    }

    function getCost(bytes32, uint256[] calldata quantities, uint256 liquidityParam)
        external
        pure
        returns (uint256)
    {
        return LMSRMath.cost(quantities, liquidityParam);
    }

    function isPricingModule() external pure returns (bool) {
        return true;
    }
}
