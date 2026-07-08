// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Supplemental tests covering the branches unit suites don't reach, to push core-contract
///         line coverage past the Stage 1 90% bar.
contract CoverageExtrasTest is Test {
    AccessControlContract acl;
    Registry registry;
    RouterContract router;
    MockAdapter adapter;
    MockERC20 tokenIn;
    MockERC20 tokenOut;

    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
    address automation = makeAddr("automation");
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
        vm.startPrank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
        acl.grantRole(acl.EXECUTOR_ROLE(), executor);
        acl.grantRole(acl.AUTOMATION_ROLE(), automation);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ Router
    function test_Router_BridgeSuccess() public {
        tokenIn.mint(user, 1_000e18);
        vm.startPrank(user);
        tokenIn.approve(address(router), 1_000e18);
        RouterContract.BridgeParams memory bp = RouterContract.BridgeParams({
            protocolId: PID,
            token: address(tokenIn),
            amount: 1_000e18,
            dstChainId: 10,
            recipient: user,
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), uint256(1_000e18))
        });
        bytes32 id = router.executeBridge(bp);
        vm.stopPrank();
        (,,,,, bool retried, bool exists) = router.failedExecutions(id);
        assertFalse(exists); // success -> no failed record
        assertFalse(retried);
    }

    function test_Router_BridgeZeroAmountReverts() public {
        RouterContract.BridgeParams memory bp;
        bp.protocolId = PID;
        bp.deadline = block.timestamp + 1;
        vm.prank(user);
        vm.expectRevert();
        router.executeBridge(bp);
    }

    function test_Router_MultiStep() public {
        RouterContract.Step[] memory steps = new RouterContract.Step[](2);
        steps[0] = RouterContract.Step({protocolId: PID, callData: abi.encode(address(tokenIn), address(tokenOut), uint256(1))});
        steps[1] = RouterContract.Step({protocolId: PID, callData: abi.encode(address(tokenIn), address(tokenOut), uint256(2))});
        vm.prank(user);
        router.executeMultiStep(steps);
    }

    function test_Router_MultiStepEmptyReverts() public {
        RouterContract.Step[] memory steps = new RouterContract.Step[](0);
        vm.prank(user);
        vm.expectRevert();
        router.executeMultiStep(steps);
    }

    function test_Router_Simulate() public view {
        bytes memory cd = abi.encode(PID, abi.encode(address(tokenIn), address(tokenOut), uint256(1_000e18)));
        (bool ok, uint256 estOut) = router.simulateExecution(cd);
        assertTrue(ok);
        assertEq(estOut, 1_000e18);
    }

    function test_Router_SetSlippageBound() public {
        vm.prank(admin);
        router.setSlippageBound(500);
        assertEq(router.maxSlippageBps(), 500);
        vm.prank(admin);
        vm.expectRevert();
        router.setSlippageBound(10_001);
    }

    function test_Router_SwapWithZeroMinUsesBound() public {
        tokenIn.mint(user, 1_000e18);
        vm.startPrank(user);
        tokenIn.approve(address(router), 1_000e18);
        RouterContract.SwapParams memory p = RouterContract.SwapParams({
            protocolId: PID,
            tokenIn: address(tokenIn),
            tokenOut: address(tokenOut),
            amountIn: 1_000e18,
            minAmountOut: 0, // derive floor from quote * (1 - maxSlippageBps)
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), uint256(1_000e18))
        });
        uint256 out = router.executeSwap(p);
        vm.stopPrank();
        assertEq(out, 1_000e18);
    }

    function test_Router_RetryUnknownReverts() public {
        vm.expectRevert();
        router.retryFailedExecution(keccak256("nope"));
    }

    function test_Router_ForwardAndExecuteExternalGuard() public {
        vm.expectRevert();
        router.forwardAndExecute(address(adapter), address(tokenIn), 1, "");
    }

    function test_Router_SwapAdapterRevertBubbles() public {
        adapter.setShouldRevert(true); // adapter reverts with a reason string -> catch Error branch
        tokenIn.mint(user, 1_000e18);
        vm.startPrank(user);
        tokenIn.approve(address(router), 1_000e18);
        RouterContract.SwapParams memory p = RouterContract.SwapParams({
            protocolId: PID,
            tokenIn: address(tokenIn),
            tokenOut: address(tokenOut),
            amountIn: 1_000e18,
            minAmountOut: 1,
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), uint256(1_000e18))
        });
        vm.expectRevert();
        router.executeSwap(p);
        vm.stopPrank();
    }

    function test_Router_SwapZeroAmountReverts() public {
        RouterContract.SwapParams memory p;
        p.protocolId = PID;
        p.deadline = block.timestamp + 1;
        vm.prank(user);
        vm.expectRevert();
        router.executeSwap(p);
    }

    // ------------------------------------------------------------------ AccessControl
    function test_ACL_SelectorRoleAuthorization() public {
        bytes4 sel = bytes4(keccak256("doThing()"));
        bytes32 execRole = acl.EXECUTOR_ROLE();
        vm.prank(admin);
        acl.setSelectorRole(sel, execRole);
        assertTrue(acl.isAuthorized(executor, sel));
        assertFalse(acl.isAuthorized(user, sel));
    }

    function test_ACL_UnrestrictedAgent() public {
        // No cap configured -> always allowed.
        assertTrue(acl.checkSpendingCap(user, type(uint256).max));
    }

    function test_ACL_TimelockWithDataSelfCall() public {
        // Propose a timelocked call to setSpendingCap on self.
        bytes memory data = abi.encodeCall(AccessControlContract.setSpendingCap, (user, 123, 1 days));
        bytes32 actionId = keccak256("cap-action");
        vm.prank(admin);
        acl.proposeAdminAction(actionId, data);
        vm.warp(block.timestamp + acl.TIMELOCK_DELAY());
        vm.prank(admin);
        acl.executeAfterTimelock(actionId);
        (uint256 cap,,,) = acl.spendingCaps(user);
        assertEq(cap, 123);
    }

    function test_ACL_ReproposeActiveReverts() public {
        bytes32 actionId = keccak256("dup");
        vm.startPrank(admin);
        acl.proposeAdminAction(actionId, "");
        vm.expectRevert();
        acl.proposeAdminAction(actionId, "");
        vm.stopPrank();
    }

    function test_ACL_ExecuteUnknownReverts() public {
        vm.prank(admin);
        vm.expectRevert();
        acl.executeAfterTimelock(keccak256("ghost"));
    }
}
