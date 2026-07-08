// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract RouterContractFuzzTest is Test {
    AccessControlContract acl;
    Registry registry;
    RouterContract router;
    MockAdapter adapter;
    MockERC20 tokenIn;
    MockERC20 tokenOut;

    address admin = makeAddr("admin");
    address user = makeAddr("user");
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
        adapter = new MockAdapter(1e18);
        tokenIn = new MockERC20("In", "IN", 18);
        tokenOut = new MockERC20("Out", "OUT", 18);
        vm.prank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
    }

    function _params(uint256 amountIn, uint256 minOut, uint256 deadline)
        internal
        view
        returns (RouterContract.SwapParams memory)
    {
        return RouterContract.SwapParams({
            protocolId: PID,
            tokenIn: address(tokenIn),
            tokenOut: address(tokenOut),
            amountIn: amountIn,
            minAmountOut: minOut,
            deadline: deadline,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), amountIn)
        });
    }

    /// @notice executeSwap either reverts or returns amountOut >= minAmountOut. Never silently less.
    function testFuzz_ExecuteSwap_NeverExceedsDeclaredSlippage(uint256 amountIn, uint256 minAmountOut) public {
        amountIn = bound(amountIn, 1, 1e24);
        minAmountOut = bound(minAmountOut, 1, 1e24);

        tokenIn.mint(user, amountIn);
        vm.prank(user);
        tokenIn.approve(address(router), amountIn);

        RouterContract.SwapParams memory p = _params(amountIn, minAmountOut, block.timestamp + 1);
        vm.prank(user);
        try router.executeSwap(p) returns (uint256 out) {
            assertGe(out, minAmountOut); // never returns less than declared minimum
        } catch {
            // revert is acceptable (e.g. slippage shortfall)
        }
    }

    /// @notice Expired deadlines always revert; the swap never executes.
    function testFuzz_ExpiredDeadlineAlwaysReverts(uint256 amountIn, uint256 deadline, uint256 nowTs) public {
        amountIn = bound(amountIn, 1, 1e24);
        nowTs = bound(nowTs, 2, 1e9);
        deadline = bound(deadline, 1, nowTs - 1); // strictly past
        vm.warp(nowTs);

        tokenIn.mint(user, amountIn);
        vm.prank(user);
        tokenIn.approve(address(router), amountIn);

        RouterContract.SwapParams memory p = _params(amountIn, 1, deadline);
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
        assertEq(tokenOut.balanceOf(user), 0); // never executed
    }
}
