// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {UMAOracleProvider} from "../../src/adapters/oracle/UMAOracleProvider.sol";
import {ChainlinkOracleProvider} from "../../src/adapters/oracle/ChainlinkOracleProvider.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockOptimisticOracleV3} from "../mocks/MockOptimisticOracleV3.sol";
import {MockAggregatorV3} from "../mocks/MockAggregatorV3.sol";

/// @notice Records resolveMarket callbacks so provider -> adapter -> PM flow is observable.
contract PMRecorder {
    bytes32 public lastMarket;
    uint8 public lastOutcome;
    bool public resolved;

    function resolveMarket(bytes32 marketId, uint8 winningOutcome) external {
        lastMarket = marketId;
        lastOutcome = winningOutcome;
        resolved = true;
    }
}

contract OracleProvidersTest is Test {
    OracleAdapterContract adapter;
    PMRecorder pm;
    address asserter = makeAddr("asserter");

    function setUp() public {
        AccessControlContract acl = AccessControlContract(
            address(
                new ERC1967Proxy(
                    address(new AccessControlContract()),
                    abi.encodeCall(AccessControlContract.initialize, (address(this)))
                )
            )
        );
        adapter = OracleAdapterContract(
            address(
                new ERC1967Proxy(
                    address(new OracleAdapterContract()),
                    abi.encodeCall(OracleAdapterContract.initialize, (address(acl), address(1)))
                )
            )
        );
        pm = new PMRecorder();
        adapter.setPredictionMarket(address(pm));
    }

    function test_UMA_TruthfulAssertion_Resolves() public {
        bytes32 marketId = keccak256("uma-market");
        MockERC20 bondTok = new MockERC20("BOND", "BND", 18);
        MockOptimisticOracleV3 oo = new MockOptimisticOracleV3(IERC20(address(bondTok)), 100e18);
        UMAOracleProvider provider = new UMAOracleProvider(address(oo), address(bondTok), address(adapter), 7200);
        adapter.setOracleSource(marketId, address(provider));

        // PM arms resolution.
        vm.prank(address(pm));
        adapter.requestResolution(marketId, "Did outcome win?");
        assertTrue(provider.isDisputeWindowOpen(marketId)); // armed, not asserted

        // Asserter bonds the winning outcome (1).
        bondTok.mint(asserter, 100e18);
        vm.startPrank(asserter);
        bondTok.approve(address(provider), 100e18);
        bytes32 assertionId = provider.assertOutcome(marketId, 1);
        vm.stopPrank();
        assertTrue(provider.isDisputeWindowOpen(marketId)); // window still open pre-expiry

        oo.setTruth(assertionId, true);
        vm.warp(block.timestamp + 7201); // past liveness
        provider.settle(marketId);

        assertTrue(pm.resolved());
        assertEq(pm.lastMarket(), marketId);
        assertEq(pm.lastOutcome(), 1);
        assertFalse(provider.isDisputeWindowOpen(marketId)); // settled
    }

    function test_UMA_FalseAssertion_AllowsReassertion() public {
        bytes32 marketId = keccak256("uma-market-2");
        MockERC20 bondTok = new MockERC20("BOND", "BND", 18);
        MockOptimisticOracleV3 oo = new MockOptimisticOracleV3(IERC20(address(bondTok)), 100e18);
        UMAOracleProvider provider = new UMAOracleProvider(address(oo), address(bondTok), address(adapter), 7200);
        adapter.setOracleSource(marketId, address(provider));

        vm.prank(address(pm));
        adapter.requestResolution(marketId, "claim");

        bondTok.mint(asserter, 200e18);
        vm.startPrank(asserter);
        bondTok.approve(address(provider), 200e18);
        bytes32 aid = provider.assertOutcome(marketId, 1);
        vm.stopPrank();

        oo.setTruth(aid, false); // rejected
        provider.settle(marketId);
        assertFalse(pm.resolved()); // no resolution on false

        // Re-assertion allowed after rejection.
        vm.prank(asserter);
        provider.assertOutcome(marketId, 0);
        assertGt(uint256(provider.assertionOf(marketId)), 0);
    }

    function test_Chainlink_PriceThreshold_Resolves() public {
        bytes32 marketId = keccak256("cl-market");
        ChainlinkOracleProvider provider = new ChainlinkOracleProvider(address(adapter));
        MockAggregatorV3 feed = new MockAggregatorV3(8, 60000e8); // BTC $60k
        adapter.setOracleSource(marketId, address(provider));

        // "BTC >= $50k ? outcome 1 : outcome 0"
        vm.prank(address(pm));
        adapter.requestResolution(marketId, abi.encode(address(feed), int256(50000e8), uint8(1), uint8(0)));
        assertFalse(provider.isDisputeWindowOpen(marketId)); // authoritative, no dispute

        provider.resolve(marketId);
        assertTrue(pm.resolved());
        assertEq(pm.lastOutcome(), 1); // 60k >= 50k
    }

    function test_Chainlink_BelowThreshold() public {
        bytes32 marketId = keccak256("cl-market-2");
        ChainlinkOracleProvider provider = new ChainlinkOracleProvider(address(adapter));
        MockAggregatorV3 feed = new MockAggregatorV3(8, 40000e8);
        adapter.setOracleSource(marketId, address(provider));

        vm.prank(address(pm));
        adapter.requestResolution(marketId, abi.encode(address(feed), int256(50000e8), uint8(1), uint8(0)));
        provider.resolve(marketId);
        assertEq(pm.lastOutcome(), 0); // 40k < 50k
    }
}
