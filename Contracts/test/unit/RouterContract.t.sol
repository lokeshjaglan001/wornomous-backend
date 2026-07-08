// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract RouterContractTest is Test {
    AccessControlContract acl;
    Registry registry;
    RouterContract router;
    MockAdapter adapter;
    MockERC20 tokenIn;
    MockERC20 tokenOut;

    address admin = makeAddr("admin");
    address user = makeAddr("user");
    address aiAgent = makeAddr("aiAgent");

    bytes32 constant PID = keccak256("MOCK");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        registry = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        router = RouterContract(
            address(new ERC1967Proxy(address(new RouterContract()), abi.encodeCall(RouterContract.initialize, (address(acl), address(registry)))))
        );

        adapter = new MockAdapter(1e18); // 1:1
        tokenIn = new MockERC20("In", "IN", 18);
        tokenOut = new MockERC20("Out", "OUT", 18);

        vm.startPrank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
        acl.grantRole(acl.AI_AGENT_ROLE(), aiAgent);
        vm.stopPrank();
    }

    function _swapParams(address _tokenIn, address _tokenOut, uint256 amountIn, uint256 minOut, uint256 deadline)
        internal
        pure
        returns (RouterContract.SwapParams memory)
    {
        return RouterContract.SwapParams({
            protocolId: PID,
            tokenIn: _tokenIn,
            tokenOut: _tokenOut,
            amountIn: amountIn,
            minAmountOut: minOut,
            deadline: deadline,
            adapterCalldata: abi.encode(_tokenIn, _tokenOut, amountIn)
        });
    }

    function test_ExecuteSwap_Succeeds() public {
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);

        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, block.timestamp + 1);
        vm.prank(user);
        uint256 out = router.executeSwap(p);

        assertEq(out, 1000);
        assertEq(tokenOut.balanceOf(user), 1000);
        assertEq(tokenIn.balanceOf(user), 0);
    }

    function test_ExecuteSwap_RevertsPastDeadline() public {
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);
        vm.warp(1000);
        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, 999);
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
    }

    function test_ExecuteSwap_RevertsOnSlippage() public {
        adapter.setRate(5e17); // 0.5:1 -> out=500
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);
        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, block.timestamp + 1);
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
    }

    function test_ExecuteSwap_RevertsNoAdapter() public {
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);
        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, block.timestamp + 1);
        p.protocolId = keccak256("UNKNOWN");
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
    }

    function test_SpendingCap_BlocksAgent() public {
        vm.prank(admin);
        acl.setSpendingCap(aiAgent, 500, 1 days);

        tokenIn.mint(aiAgent, 1000);
        vm.prank(aiAgent);
        tokenIn.approve(address(router), 1000);

        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, block.timestamp + 1);
        vm.prank(aiAgent);
        vm.expectRevert(); // 1000 > cap 500
        router.executeSwap(p);
    }

    function test_RetryFailedExecution_OnceOnly() public {
        // Force a bridge failure to create a retryable record.
        adapter.setShouldRevert(true);
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);

        RouterContract.BridgeParams memory bp = RouterContract.BridgeParams({
            protocolId: PID,
            token: address(tokenIn),
            amount: 1000,
            dstChainId: 10,
            recipient: user,
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), uint256(1000))
        });
        vm.prank(user);
        bytes32 execId = router.executeBridge(bp);

        // Now fix the adapter and retry once.
        adapter.setShouldRevert(false);
        router.retryFailedExecution(execId);

        // Second retry must revert.
        vm.expectRevert();
        router.retryFailedExecution(execId);
    }

    function test_PausedBlocksSwap() public {
        vm.prank(admin);
        acl.pauseGlobal();
        tokenIn.mint(user, 1000);
        vm.prank(user);
        tokenIn.approve(address(router), 1000);
        RouterContract.SwapParams memory p = _swapParams(address(tokenIn), address(tokenOut), 1000, 1000, block.timestamp + 1);
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
    }
}
