// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {UD60x18, ud, exp, ln, unwrap} from "@prb/math/src/UD60x18.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SafeExecution} from "./SafeExecution.sol";

/// @title LMSRMath
/// @notice Fixed-point LMSR (Logarithmic Market Scoring Rule) math for WORNOMOUS prediction markets.
/// @dev Uses PRBMath `UD60x18` (unsigned 18-decimal fixed point). Quantities are non-negative share
///      counts, so all intermediate values (exp, the sum, and its ln) are >= 1e18 and never negative
///      — `UD60x18` is therefore sufficient and cheaper than `SD59x18`. `costOfTrade` is the only
///      value that can be negative (a sell), and it is returned as an `int256` difference of two
///      non-negative costs. Correctness is prioritised over gas: an off-by-one-bit exp error can
///      create arbitrage that drains the maker, so we lean on PRBMath's audited exp/ln.
library LMSRMath {
    error InvalidLiquidity();
    error TooFewOutcomes();

    /// @notice LMSR cost function: C(q) = b * ln( sum_i exp(q_i / b) ), 18-decimal fixed point.
    function cost(uint256[] memory quantities, uint256 liquidityParam) internal pure returns (uint256) {
        if (liquidityParam == 0) revert InvalidLiquidity();
        if (quantities.length < 2) revert TooFewOutcomes();

        UD60x18 b = ud(liquidityParam);
        UD60x18 sumExp = _sumExp(quantities, b);
        // C = b * ln(sumExp). sumExp >= n >= 2 > 1e18, so ln is well-defined and non-negative.
        return unwrap(b.mul(ln(sumExp)));
    }

    /// @notice Instantaneous LMSR price of `outcome`: p_i = exp(q_i/b) / sum_j exp(q_j/b).
    ///         Always strictly in (0, 1e18) for valid inputs.
    function price(uint256[] memory quantities, uint8 outcome, uint256 liquidityParam)
        internal
        pure
        returns (uint256)
    {
        if (liquidityParam == 0) revert InvalidLiquidity();
        if (quantities.length < 2) revert TooFewOutcomes();
        if (outcome >= quantities.length) revert SafeExecution.ZeroAmount();

        UD60x18 b = ud(liquidityParam);
        UD60x18 sumExp = _sumExp(quantities, b);
        UD60x18 numerator = exp(ud(quantities[outcome]).div(b));
        return unwrap(numerator.div(sumExp));
    }

    /// @notice cost(after) - cost(before). Positive => trader pays; negative => trader is credited.
    function costOfTrade(
        uint256[] memory quantitiesBefore,
        uint256[] memory quantitiesAfter,
        uint256 liquidityParam
    ) internal pure returns (int256) {
        uint256 cBefore = cost(quantitiesBefore, liquidityParam);
        uint256 cAfter = cost(quantitiesAfter, liquidityParam);
        return SafeCast.toInt256(cAfter) - SafeCast.toInt256(cBefore);
    }

    /// @dev sum_i exp(q_i / b).
    function _sumExp(uint256[] memory quantities, UD60x18 b) private pure returns (UD60x18 sumExp) {
        sumExp = ud(0);
        for (uint256 i; i < quantities.length; ++i) {
            sumExp = sumExp.add(exp(ud(quantities[i]).div(b)));
        }
    }
}
