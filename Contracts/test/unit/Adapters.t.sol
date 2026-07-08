// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {UniswapAdapter} from "../../src/adapters/UniswapAdapter.sol";
import {AaveAdapter} from "../../src/adapters/AaveAdapter.sol";
import {LidoAdapter} from "../../src/adapters/LidoAdapter.sol";
import {BridgeAdapter} from "../../src/adapters/BridgeAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockSwapRouter, MockAavePool, MockLido, MockTokenMessenger} from "../mocks/MockExternalProtocols.sol";

contract AdaptersTest is Test {
    MockERC20 tokenIn;
    MockERC20 tokenOut;
    address caller = makeAddr("router"); // stands in for RouterContract

    function setUp() public {
        tokenIn = new MockERC20("In", "IN", 18);
        tokenOut = new MockERC20("Out", "OUT", 18);
    }

    function test_UniswapAdapter_Swap() public {
        MockSwapRouter router = new MockSwapRouter();
        UniswapAdapter adapter = new UniswapAdapter(address(router));

        // Router pattern: funds land on the adapter, then executeAdapter is called by the caller.
        tokenIn.mint(address(adapter), 1_000e18);
        UniswapAdapter.SwapArgs memory args = UniswapAdapter.SwapArgs({
            tokenIn: address(tokenIn),
            tokenOut: address(tokenOut),
            fee: 3000,
            amountIn: 1_000e18,
            amountOutMinimum: 900e18,
            expectedOut: 1_000e18
        });
        vm.prank(caller);
        uint256 out = adapter.executeAdapter(abi.encode(args));
        assertEq(out, 1_000e18);
        assertEq(tokenOut.balanceOf(caller), 1_000e18);
        assertEq(adapter.getQuote(abi.encode(args)), 1_000e18);
    }

    function test_AaveAdapter_SupplyAndWithdraw() public {
        MockAavePool pool = new MockAavePool();
        AaveAdapter adapter = new AaveAdapter(address(pool));

        tokenIn.mint(address(adapter), 500e18);
        AaveAdapter.AaveArgs memory supplyArgs = AaveAdapter.AaveArgs({
            action: AaveAdapter.Action.Supply,
            asset: address(tokenIn),
            amount: 500e18,
            onBehalfOf: caller
        });
        vm.prank(caller);
        adapter.executeAdapter(abi.encode(supplyArgs));
        assertEq(pool.supplied(address(tokenIn), caller), 500e18);

        // Withdraw path pulls from the pool back to the caller.
        AaveAdapter.AaveArgs memory wArgs = AaveAdapter.AaveArgs({
            action: AaveAdapter.Action.Withdraw,
            asset: address(tokenIn),
            amount: 500e18,
            onBehalfOf: caller
        });
        vm.prank(caller);
        uint256 got = adapter.executeAdapter(abi.encode(wArgs));
        assertEq(got, 500e18);
        assertEq(tokenIn.balanceOf(caller), 500e18);
    }

    function test_LidoAdapter_Stake() public {
        MockLido lido = new MockLido();
        LidoAdapter adapter = new LidoAdapter(address(lido));

        // Fund adapter with ETH, then stake.
        vm.deal(address(adapter), 10 ether);
        vm.prank(caller);
        uint256 shares = adapter.executeAdapter("");
        assertEq(shares, 10 ether);
        assertEq(lido.balanceOf(caller), 10 ether);
        assertEq(adapter.getPositions(caller), abi.encode(uint256(10 ether)));
    }

    function test_BridgeAdapter_Burn() public {
        MockTokenMessenger messenger = new MockTokenMessenger();
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        BridgeAdapter adapter = new BridgeAdapter(address(messenger), address(usdc));

        usdc.mint(address(adapter), 1_000e6);
        BridgeAdapter.BridgeArgs memory args = BridgeAdapter.BridgeArgs({
            amount: 1_000e6,
            destinationDomain: 3,
            mintRecipient: bytes32(uint256(uint160(caller)))
        });
        vm.prank(caller);
        uint256 out = adapter.executeAdapter(abi.encode(args));
        assertEq(out, 1_000e6);
        assertEq(messenger.lastBurned(), 1_000e6);
        assertEq(usdc.balanceOf(address(adapter)), 0); // burned
    }

    function test_RiskScores() public {
        assertEq(new UniswapAdapter(address(new MockSwapRouter())).getRiskScore(), 10);
        assertEq(new AaveAdapter(address(new MockAavePool())).getRiskScore(), 20);
        assertEq(new LidoAdapter(address(new MockLido())).getRiskScore(), 25);
        assertEq(new BridgeAdapter(address(new MockTokenMessenger()), address(tokenIn)).getRiskScore(), 15);
    }
}
