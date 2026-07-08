// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {UserOperation} from "@account-abstraction/contracts/interfaces/UserOperation.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {WORNOMOUSStage2Stack} from "../util/WORNOMOUSStage2Deployer.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {RewardsContract} from "../../src/core/RewardsContract.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {SmartAccountContract} from "../../src/wallet/SmartAccountContract.sol";
import {MockOracleProvider} from "../mocks/MockOracleProvider.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice End-to-end Stage 2 workflow layered on the full Stage 1 stack.
contract Stage2WorkflowTest is Test {
    using MessageHashUtils for bytes32;

    WORNOMOUSStage2Stack stack;
    PredictionMarketContract pm;
    OracleAdapterContract oa;
    SettlementContract settlement;
    RewardsContract rewards;
    AccessControlContract acl;
    MockEntryPoint entryPoint;

    MockOracleProvider provider;
    MockERC20 collateral;
    MockERC20 rewardToken;

    address admin = makeAddr("admin");
    address bob = makeAddr("bob");
    address lp = makeAddr("lp");
    address creator = makeAddr("creator");
    address owner;
    uint256 ownerPk;
    address sessionKey;
    uint256 sessionPk;

    SmartAccountContract account;
    bytes32 constant MKT = keccak256("STAGE2-MARKET");

    function setUp() public {
        (owner, ownerPk) = makeAddrAndKey("owner");
        (sessionKey, sessionPk) = makeAddrAndKey("session");

        entryPoint = new MockEntryPoint();
        stack = new WORNOMOUSStage2Stack();
        stack.deployStage2(admin, IEntryPoint(address(entryPoint)));
        pm = stack.predictionMarket();
        oa = stack.oracleAdapter();
        settlement = stack.settlement();
        rewards = stack.rewards();
        acl = stack.acl();

        collateral = new MockERC20("Collateral", "COL", 18);
        rewardToken = new MockERC20("Reward", "RWD", 18);
        provider = new MockOracleProvider(address(oa));

        vm.startPrank(admin);
        oa.setOracleSource(MKT, address(provider)); // step 3
        rewards.setRewardToken(address(rewardToken));
        vm.stopPrank();
        rewardToken.mint(address(rewards), 1_000_000e18);
    }

    function test_FullStage2Workflow() public {
        // Step 4: smart account + session key allowing PredictionMarket.buy.
        account = SmartAccountContract(payable(stack.walletFactory().createAccount(owner, keccak256("acct"))));
        bytes4[] memory sels = new bytes4[](1);
        sels[0] = PredictionMarketContract.buy.selector;
        uint256[] memory words = new uint256[](1);
        words[0] = 2; // buy(bytes32 marketId, uint8 outcome, uint256 amount) -> amount is word 2
        vm.prank(owner);
        account.registerSessionKey(sessionKey, block.timestamp + 30 days, sels, words);

        // Step 5: create a binary LMSR market.
        collateral.mint(creator, 10_000e18);
        vm.startPrank(creator);
        collateral.approve(address(pm), 10_000e18);
        pm.createMarket(
            MKT,
            PredictionMarketContract.MarketParams({
                numOutcomes: 2,
                liquidityParam: 100e18,
                fundingTime: 0,
                openTime: block.timestamp,
                closeTime: block.timestamp + 1 days,
                resolveTime: block.timestamp + 1 days,
                resolutionTimeout: 2 days,
                collateralToken: bytes32(uint256(uint160(address(collateral))))
            }),
            address(stack.pricingModule())
        );
        vm.stopPrank();

        // Fund the smart account and approve the market (owner-authorised).
        collateral.mint(address(account), 5_000e18);
        vm.prank(owner);
        account.execute(address(collateral), 0, abi.encodeCall(IERC20.approve, (address(pm), type(uint256).max)));

        // Step 6: buy outcome 0 through the smart account via the session key (full 4337 flow).
        uint256 priceBefore = pm.getPrice(MKT, 0);
        _sessionBuy(0, 100e18);
        assertEq(pm.shares(MKT, 0, address(account)), 100e18, "account holds outcome-0 shares");
        assertGt(pm.getPrice(MKT, 0), priceBefore, "price moved up");

        // Step 7: second user (plain EOA) buys outcome 1.
        collateral.mint(bob, 5_000e18);
        vm.startPrank(bob);
        collateral.approve(address(pm), type(uint256).max);
        pm.buy(MKT, 1, 40e18);
        vm.stopPrank();
        assertEq(pm.shares(MKT, 1, bob), 40e18);

        // Step 11 (pause mid-flow): global pause blocks trading.
        vm.prank(admin);
        acl.pauseGlobal();
        vm.startPrank(bob);
        vm.expectRevert();
        pm.buy(MKT, 1, 1e18);
        vm.stopPrank();
        vm.prank(admin);
        acl.unpauseGlobal();

        // Step 8: resolve to outcome 0 via the oracle callback.
        vm.warp(block.timestamp + 1 days + 1);
        pm.requestResolution(MKT, "");
        provider.pushResult(MKT, 0);
        assertEq(pm.getMarketStatus(MKT), uint8(PredictionMarketContract.Status.Resolved), "Resolved");

        // Step 9: winner (smart account) claims; loser (bob) has zero.
        assertGt(settlement.getClaimable(address(account), MKT), 0, "winner claimable");
        assertEq(settlement.getClaimable(bob, MKT), 0, "loser zero");
        uint256 accBalBefore = collateral.balanceOf(address(account));
        vm.prank(owner);
        account.execute(address(settlement), 0, abi.encodeCall(SettlementContract.claim, (MKT)));
        assertGt(collateral.balanceOf(address(account)), accBalBefore, "winner paid out");

        // Step 10: LP rewards accrue (via the trusted PredictionMarket) then claim.
        vm.prank(address(pm));
        rewards.accrueRewards(lp, MKT, 250e18);
        vm.prank(lp);
        uint256 claimed = rewards.claimRewards(lp);
        assertEq(claimed, 250e18);
        assertEq(rewardToken.balanceOf(lp), 250e18);

        console2.log("=== Stage 2 Workflow: ALL STEPS PASSED ===");
    }

    function _sessionBuy(uint8 outcome, uint256 amount) internal {
        bytes memory inner = abi.encodeCall(PredictionMarketContract.buy, (MKT, outcome, amount));
        bytes memory cd = abi.encodeCall(SmartAccountContract.execute, (address(pm), 0, inner));
        UserOperation memory op = UserOperation({
            sender: address(account),
            nonce: 0,
            initCode: "",
            callData: cd,
            callGasLimit: 3_000_000,
            verificationGasLimit: 2_000_000,
            preVerificationGas: 0,
            maxFeePerGas: 0,
            maxPriorityFeePerGas: 0,
            paymasterAndData: "",
            signature: ""
        });
        bytes32 h = entryPoint.getUserOpHash(op).toEthSignedMessageHash();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(sessionPk, h);
        op.signature = abi.encodePacked(r, s, v);
        UserOperation[] memory ops = new UserOperation[](1);
        ops[0] = op;
        entryPoint.handleOps(ops);
    }
}
