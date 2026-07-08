// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {WORNOMOUSStack} from "../util/WORNOMOUSDeployer.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {EscrowContract} from "../../src/core/EscrowContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice End-to-end Stage 1 workflow across all 8 proxied core contracts + a mock adapter.
contract Stage1WorkflowTest is Test {
    WORNOMOUSStack stack;
    AccessControlContract acl;
    Registry registry;
    RouterContract router;
    VaultContract vault;
    EscrowContract escrow;
    SettlementContract settlement;
    TreasuryContract treasury;
    FeeCollector feeCollector;

    MockAdapter adapter;
    MockERC20 tokenIn;
    MockERC20 tokenOut; // also the vault asset

    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
    address automation = makeAddr("automation");
    address user = makeAddr("user");
    address recipient = makeAddr("recipient");
    address rewardWallet = makeAddr("rewardWallet");

    bytes32 constant PID = keccak256("MOCK");
    uint256 constant MSIG_THRESHOLD = 1_000e18;
    uint256 constant REQUIRED_CONFS = 2;

    function setUp() public {
        // Step 1: deploy the full proxied core stack in dependency order.
        stack = new WORNOMOUSStack();
        stack.deployStage1(admin, MSIG_THRESHOLD, REQUIRED_CONFS);
        acl = stack.acl();
        registry = stack.registry();
        router = stack.router();
        escrow = stack.escrow();
        settlement = stack.settlement();
        treasury = stack.treasury();
        feeCollector = stack.feeCollector();

        tokenIn = new MockERC20("In", "IN", 18);
        tokenOut = new MockERC20("Out", "OUT", 18);
        vault = stack.deployVault(admin, IERC20(address(tokenOut)), "WORNOMOUS Vault", "fVLT");

        adapter = new MockAdapter(1e18); // 1:1

        // Roles + wiring.
        vm.startPrank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
        acl.grantRole(acl.EXECUTOR_ROLE(), executor);
        acl.grantRole(acl.AUTOMATION_ROLE(), automation);
        acl.grantRole(acl.AI_AGENT_ROLE(), user);
        acl.setSpendingCap(user, 10_000e18, 30 days);
        vault.setRegistry(address(registry));
        feeCollector.setAuthorizedCollector(address(this), true);
        vm.stopPrank();
    }

    function test_FullStage1Workflow() public {
        // Step 4: fund the user.
        tokenIn.mint(user, 5_000e18);

        // Step 5: user (AI agent) swaps via the router.
        vm.startPrank(user);
        tokenIn.approve(address(router), 2_000e18);
        RouterContract.SwapParams memory sp = RouterContract.SwapParams({
            protocolId: PID,
            tokenIn: address(tokenIn),
            tokenOut: address(tokenOut),
            amountIn: 2_000e18,
            minAmountOut: 2_000e18,
            deadline: block.timestamp + 1,
            adapterCalldata: abi.encode(address(tokenIn), address(tokenOut), uint256(2_000e18))
        });
        vm.expectEmit(false, true, false, false, address(router));
        emit RouterContract.ExecutionStarted(bytes32(0), user, PID);
        uint256 out = router.executeSwap(sp);
        vm.stopPrank();

        assertEq(out, 2_000e18, "swap output");
        assertEq(tokenOut.balanceOf(user), 2_000e18, "user got tokenOut");
        (,,, uint256 spent) = acl.spendingCaps(user);
        assertEq(spent, 2_000e18, "spending cap decremented");

        // Step 6: user deposits the received tokenOut into the vault.
        vm.startPrank(user);
        tokenOut.approve(address(vault), 2_000e18);
        uint256 shares = vault.deposit(2_000e18, user);
        vm.stopPrank();
        assertGt(shares, 0, "shares minted");
        assertEq(vault.totalAssets(), 2_000e18, "vault holds assets");

        // Step 7: admin/executor rebalances; value preserved (1:1 adapter).
        uint256 assetsBefore = vault.totalAssets();
        bytes memory strat = abi.encode(PID, uint256(500e18), abi.encode(address(tokenOut), address(tokenOut), uint256(500e18)));
        vm.prank(executor);
        vault.rebalance(strat);
        assertGe(vault.totalAssets(), assetsBefore, "rebalance never loses value");

        // Step 8: bridge escrow flow — lock then release.
        tokenIn.mint(user, 1_000e18);
        vm.startPrank(user);
        tokenIn.approve(address(escrow), 1_000e18);
        escrow.lock(keccak256("bridge-1"), address(tokenIn), recipient, 1_000e18, keccak256("cond"), block.timestamp + 1 days);
        vm.stopPrank();
        vm.prank(automation);
        escrow.release(keccak256("bridge-1"));
        assertEq(tokenIn.balanceOf(recipient), 1_000e18, "escrow released to recipient");

        // Step 9: fee collection + distribution.
        MockERC20 feeToken = new MockERC20("Fee", "FEE", 18);
        feeToken.mint(address(this), 1_000e18);
        feeToken.approve(address(feeCollector), 1_000e18);
        feeCollector.collectFee(keccak256("SWAP"), address(feeToken), 1_000e18);
        assertEq(feeCollector.accumulatedFees(address(feeToken)), 1_000e18);

        address[] memory rs = new address[](2);
        uint256[] memory shBps = new uint256[](2);
        rs[0] = address(treasury);
        rs[1] = rewardWallet;
        shBps[0] = 8000;
        shBps[1] = 2000;
        vm.prank(admin);
        feeCollector.distributeFees(address(feeToken), rs, shBps);
        assertEq(feeToken.balanceOf(address(treasury)), 800e18, "treasury fee split");
        assertEq(feeToken.balanceOf(rewardWallet), 200e18, "reward fee split");

        // Step 10: treasury withdrawals — below then above the multi-sig threshold.
        MockERC20 tToken = new MockERC20("Treas", "TRS", 18);
        tToken.mint(address(this), 10_000e18);
        tToken.approve(address(treasury), 10_000e18);
        treasury.depositERC20(address(tToken), 10_000e18);

        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 wSmall = treasury.scheduleWithdrawal(address(tToken), recipient, 500e18, unlock);
        vm.warp(unlock);
        treasury.executeWithdrawal(wSmall); // below threshold: no confirmations needed
        assertEq(tToken.balanceOf(recipient), 500e18, "small withdrawal");

        vm.prank(admin);
        bytes32 wBig = treasury.scheduleWithdrawal(address(tToken), recipient, 2_000e18, block.timestamp + 1 days);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(); // above threshold, unconfirmed
        treasury.executeWithdrawal(wBig);
        vm.prank(admin);
        treasury.confirmWithdrawal(wBig);
        // second confirmer
        address admin2 = makeAddr("admin2");
        bytes32 adminRole = acl.ADMIN_ROLE();
        vm.prank(admin);
        acl.grantRole(adminRole, admin2);
        vm.prank(admin2);
        treasury.confirmWithdrawal(wBig);
        treasury.executeWithdrawal(wBig);
        assertEq(tToken.balanceOf(recipient), 2_500e18, "big withdrawal after confirmations");

        // Step 11: settlement distribute + claim.
        MockERC20 sToken = new MockERC20("Set", "SET", 18);
        address[] memory users = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        users[0] = user;
        users[1] = recipient;
        amounts[0] = 300e18;
        amounts[1] = 100e18;
        sToken.mint(address(settlement), 400e18);
        vm.prank(executor);
        settlement.distribute(keccak256("payout"), address(sToken), users, amounts);
        assertEq(settlement.getClaimable(user, keccak256("payout")), 300e18);
        vm.prank(user);
        settlement.claim(keccak256("payout"));
        assertEq(sToken.balanceOf(user), 300e18, "settlement claim");

        // Step 12: global pause blocks swaps; unpause restores.
        vm.prank(admin);
        acl.pauseGlobal();
        vm.startPrank(user);
        tokenIn.mint(user, 100e18);
        tokenIn.approve(address(router), 100e18);
        RouterContract.SwapParams memory sp2 = sp;
        sp2.amountIn = 100e18;
        sp2.minAmountOut = 100e18;
        sp2.deadline = block.timestamp + 1;
        sp2.adapterCalldata = abi.encode(address(tokenIn), address(tokenOut), uint256(100e18));
        vm.expectRevert();
        router.executeSwap(sp2);
        vm.stopPrank();

        vm.prank(admin);
        acl.unpauseGlobal();
        vm.startPrank(user);
        uint256 out2 = router.executeSwap(sp2);
        vm.stopPrank();
        assertEq(out2, 100e18, "swap works after unpause");

        console2.log("=== Stage 1 Workflow: ALL STEPS PASSED ===");
    }
}
