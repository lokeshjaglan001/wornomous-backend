// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IPricingModule} from "../../src/interfaces/IPricingModule.sol";

/// @notice Deliberately simple LINEAR pricing module for isolating PredictionMarketContract
///         lifecycle mechanics from LMSR numerical edge cases. cost(q) = sum(q_i); price is the
///         outcome's share of the total. Preserves the solvency property sum(q) >= max_i q_i.
contract MockPricingModule is IPricingModule {
    function getPrice(bytes32, uint8 outcome, uint256[] calldata quantities, uint256)
        external
        pure
        returns (uint256)
    {
        uint256 sum;
        for (uint256 i; i < quantities.length; ++i) {
            sum += quantities[i];
        }
        if (sum == 0) return 1e18 / quantities.length; // uniform prior
        return (quantities[outcome] * 1e18) / sum;
    }

    function getCostOfTrade(bytes32, uint256[] calldata before, uint256[] calldata afterQ, uint256)
        external
        pure
        returns (int256)
    {
        return int256(_sum(afterQ)) - int256(_sum(before));
    }

    function getCost(bytes32, uint256[] calldata quantities, uint256) external pure returns (uint256) {
        return _sum(quantities);
    }

    function isPricingModule() external pure returns (bool) {
        return true;
    }

    function _sum(uint256[] calldata a) private pure returns (uint256 s) {
        for (uint256 i; i < a.length; ++i) {
            s += a[i];
        }
    }
}
