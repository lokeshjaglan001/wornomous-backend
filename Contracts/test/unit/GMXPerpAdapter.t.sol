// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {GMXPerpAdapter} from "../../src/adapters/GMXPerpAdapter.sol";
import {IPerpMarket, IPerpCallbackReceiver} from "../../src/interfaces/IPerpMarket.sol";
import {OrderProps, EventLogData} from "../../src/interfaces/IGMX.sol";
import {IPerpOracleModule} from "../../src/interfaces/IPerpOracleModule.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {MockGMXExchangeRouter} from "../mocks/MockGMXExchangeRouter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Unit test for GMXPerpAdapter's order-metadata + GMX->perp callback translation. This test
///         contract plays the PerpetualContract (implements IPerpCallbackReceiver) and the GMX
///         OrderHandler (the authorized callback caller). GMX internals are mocked; live GMX is covered
///         by the env-gated fork test.
/// @notice Live-read module double: adapter delegates isLiquidatable/getFundingRate here.
contract MockPerpOracleModule is IPerpOracleModule {
    bool public liq;
    int256 public funding;

    function set(bool l, int256 f) external {
        liq = l;
        funding = f;
    }

    function isLiquidatable(bytes32) external view returns (bool) {
        return liq;
    }

    function getFundingRate(address) external view returns (int256) {
        return funding;
    }
}

contract GMXPerpAdapterTest is Test, IPerpCallbackReceiver {
    GMXPerpAdapter adapter;
    MockGMXExchangeRouter router;
    MockERC20 collateral;
    address handler = makeAddr("orderHandler");
    address market = makeAddr("market");

    // recorded callbacks
    bytes32 public lastKey;
    bytes32 public lastPositionKey;
    bool public lastIncrease;
    uint256 public lastReturned;
    bool public cancelled;
    uint256 public lastRefund;

    function onOrderExecuted(bytes32 key, bytes32 pk, bool increase, uint256 returned) external {
        lastKey = key;
        lastPositionKey = pk;
        lastIncrease = increase;
        lastReturned = returned;
    }

    function onOrderCancelled(bytes32 key, uint256 refund) external {
        lastKey = key;
        cancelled = true;
        lastRefund = refund;
    }

    function setUp() public {
        AccessControlContract acl = AccessControlContract(
            address(
                new ERC1967Proxy(
                    address(new AccessControlContract()),
                    abi.encodeCall(AccessControlContract.initialize, (address(this)))
                )
            )
        );
        router = new MockGMXExchangeRouter(makeAddr("gmxRouter"));
        collateral = new MockERC20("USDC", "USDC", 6);
        adapter = new GMXPerpAdapter(address(router), makeAddr("orderVault"), address(acl));
        adapter.setOrderHandler(handler);
    }

    function _openOrder() internal view returns (IPerpMarket.OpenOrder memory) {
        return IPerpMarket.OpenOrder(market, address(collateral), 100e6, 0, 300e6, 0, 0);
    }

    function test_Increase_ExecutionCallback_ForwardsToPerp() public {
        collateral.mint(address(this), 100e6);
        collateral.approve(address(adapter), 100e6);
        bytes32 orderKey = adapter.createIncreaseOrder(_openOrder());

        OrderProps memory op;
        EventLogData memory ev;
        vm.prank(handler);
        adapter.afterOrderExecution(orderKey, op, ev);

        assertEq(lastKey, orderKey);
        assertTrue(lastIncrease);
        assertEq(lastReturned, 0);
        assertEq(lastPositionKey, adapter.positionKey(address(adapter), market, address(collateral), true));
    }

    function test_Decrease_ExecutionCallback_ForwardsCollateral() public {
        IPerpMarket.CloseOrder memory co = IPerpMarket.CloseOrder(
            keccak256("pos"), market, address(collateral), 300e6, 0, 0, 0, address(this)
        );
        bytes32 orderKey = adapter.createDecreaseOrder(co);

        // Simulate GMX returning realised collateral to the adapter.
        collateral.mint(address(adapter), 90e6);

        OrderProps memory op;
        EventLogData memory ev;
        vm.prank(handler);
        adapter.afterOrderExecution(orderKey, op, ev);

        assertFalse(lastIncrease);
        assertEq(lastReturned, 90e6);
        assertEq(collateral.balanceOf(address(this)), 90e6); // forwarded to the perp
    }

    function test_CancellationCallback_RefundsToPerp() public {
        collateral.mint(address(this), 100e6);
        collateral.approve(address(adapter), 100e6);
        bytes32 orderKey = adapter.createIncreaseOrder(_openOrder());
        // Adapter holds the 100e6 collateral it pulled; GMX cancel leaves it here to be refunded.

        OrderProps memory op;
        EventLogData memory ev;
        vm.prank(handler);
        adapter.afterOrderCancellation(orderKey, op, ev);

        assertTrue(cancelled);
        assertEq(lastRefund, 100e6);
        assertEq(collateral.balanceOf(address(this)), 100e6);
    }

    function test_OracleModule_DelegatesLiquidatableAndFunding() public {
        // Default (unwired): safe conservative reads.
        assertFalse(adapter.isLiquidatable(keccak256("p")));
        assertEq(adapter.getFundingRate(market), 0);

        // Wired: adapter delegates to the live module.
        MockPerpOracleModule mod = new MockPerpOracleModule();
        mod.set(true, -42);
        adapter.setOracleModule(address(mod));
        assertTrue(adapter.isLiquidatable(keccak256("p")));
        assertEq(adapter.getFundingRate(market), -42);
    }

    function test_Callback_OnlyOrderHandler() public {
        collateral.mint(address(this), 100e6);
        collateral.approve(address(adapter), 100e6);
        bytes32 orderKey = adapter.createIncreaseOrder(_openOrder());

        OrderProps memory op;
        EventLogData memory ev;
        vm.prank(makeAddr("attacker"));
        vm.expectRevert();
        adapter.afterOrderExecution(orderKey, op, ev);
    }
}
