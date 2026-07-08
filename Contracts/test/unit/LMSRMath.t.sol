// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {LMSRMath} from "../../src/libraries/LMSRMath.sol";

/// @notice LMSRMath is a library of `internal` functions — the test contract inlines them and can
///         call them directly. Reference values were computed with a Python/numpy script and
///         hardcoded here; tolerance is 1e-6 expressed in 18-decimal fixed point (1e12).
contract LMSRMathTest is Test {
    uint256 constant WAD = 1e18;
    uint256 constant TOL = 1e12; // 1e-6 in 18-dec terms

    function _arr(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    // ---- Reference values (b = 1e18 unless noted), computed offline ----
    function test_Ref_Cost_ZeroVector() public pure {
        // C([0,0]) = b*ln(2) = 0.6931471805599453e18
        assertApproxEqAbs(LMSRMath.cost(_arr(0, 0), WAD), 693147180559945309, TOL);
    }

    function test_Ref_Price_Symmetric() public pure {
        // price([0,0], 0) = 0.5
        assertApproxEqAbs(LMSRMath.price(_arr(0, 0), 0, WAD), 5e17, TOL);
    }

    function test_Ref_Cost_Skewed() public pure {
        // C([1,0], b=1) = ln(e + 1) = 1.3132616875182228e18
        assertApproxEqAbs(LMSRMath.cost(_arr(WAD, 0), WAD), 1313261687518222834, TOL);
    }

    function test_Ref_Price_Skewed() public pure {
        // price([1,0],0,b=1) = e/(e+1) = 0.7310585786300049e18 ; outcome1 = 0.2689414...
        assertApproxEqAbs(LMSRMath.price(_arr(WAD, 0), 0, WAD), 731058578630004896, TOL);
        assertApproxEqAbs(LMSRMath.price(_arr(WAD, 0), 1, WAD), 268941421369995104, TOL);
    }

    function test_Ref_CostOfTrade_Positive() public pure {
        // buying outcome0 from [0,0]->[1,0] costs C([1,0])-C([0,0]) = 1.31326 - 0.69315 = 0.62011e18
        int256 c = LMSRMath.costOfTrade(_arr(0, 0), _arr(WAD, 0), WAD);
        assertGt(c, 0);
        // forge-lint: disable-next-line(unsafe-typecast)
        assertApproxEqAbs(uint256(c), 620114506958277525, TOL);
    }

    function test_Ref_LargerLiquidity() public pure {
        // b=10: C([0,0]) = 10*ln(2) = 6.931471805599453e18
        assertApproxEqAbs(LMSRMath.cost(_arr(0, 0), 10 * WAD), 6931471805599453094, TOL);
    }

    // ---- Fuzz: price always strictly in (0, 1e18) ----
    function testFuzz_Price_AlwaysBetweenZeroAndOne(uint256[2] memory q, uint256 b) public pure {
        b = bound(b, WAD, 100 * WAD);
        uint256 q0 = bound(q[0], 0, 30 * WAD);
        uint256 q1 = bound(q[1], 0, 30 * WAD);
        uint256[] memory quantities = _arr(q0, q1);

        uint256 p0 = LMSRMath.price(quantities, 0, b);
        uint256 p1 = LMSRMath.price(quantities, 1, b);
        assertGt(p0, 0);
        assertLt(p0, WAD);
        assertGt(p1, 0);
        assertLt(p1, WAD);
    }

    // ---- Fuzz: binary market prices sum to ~1 ----
    function testFuzz_PricesSumToOne(uint256[2] memory q, uint256 b) public pure {
        b = bound(b, WAD, 100 * WAD);
        uint256 q0 = bound(q[0], 0, 30 * WAD);
        uint256 q1 = bound(q[1], 0, 30 * WAD);
        uint256[] memory quantities = _arr(q0, q1);

        uint256 sum = LMSRMath.price(quantities, 0, b) + LMSRMath.price(quantities, 1, b);
        assertApproxEqAbs(sum, WAD, TOL);
    }
}
