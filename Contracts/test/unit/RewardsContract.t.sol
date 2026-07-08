// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {RewardsContract} from "../../src/core/RewardsContract.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract RewardsContractTest is Test {
    AccessControlContract acl;
    RewardsContract rewards;
    MockERC20 token;

    address admin = makeAddr("admin");
    address pm = makeAddr("predictionMarket");
    address lp = makeAddr("lp");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        rewards = RewardsContract(
            address(new ERC1967Proxy(address(new RewardsContract()), abi.encodeCall(RewardsContract.initialize, (address(acl)))))
        );
        token = new MockERC20("Rwd", "RWD", 18);
        vm.startPrank(admin);
        rewards.setPredictionMarket(pm);
        rewards.setRewardToken(address(token));
        vm.stopPrank();
        token.mint(address(rewards), 1_000_000e18);
    }

    function test_Accrue_OnlyPredictionMarket() public {
        vm.prank(lp);
        vm.expectRevert();
        rewards.accrueRewards(lp, keccak256("m1"), 100e18);
    }

    function test_ClaimAcrossMultipleMarkets() public {
        vm.startPrank(pm);
        rewards.accrueRewards(lp, keccak256("m1"), 100e18);
        rewards.accrueRewards(lp, keccak256("m2"), 50e18);
        vm.stopPrank();

        vm.prank(lp);
        uint256 claimed = rewards.claimRewards(lp);
        assertEq(claimed, 150e18);
        assertEq(token.balanceOf(lp), 150e18);
    }

    function test_DoubleClaimReverts() public {
        vm.prank(pm);
        rewards.accrueRewards(lp, keccak256("m1"), 100e18);
        vm.startPrank(lp);
        rewards.claimRewards(lp);
        vm.expectRevert();
        rewards.claimRewards(lp);
        vm.stopPrank();
    }

    function test_Pagination_ClaimsRemainderInSecondCall() public {
        uint256 cap = rewards.MAX_MARKETS_PER_CLAIM();
        uint256 total = cap + 10; // exceed the per-call cap
        vm.startPrank(pm);
        for (uint256 i; i < total; ++i) {
            rewards.accrueRewards(lp, keccak256(abi.encode("m", i)), 1e18);
        }
        vm.stopPrank();

        vm.startPrank(lp);
        uint256 first = rewards.claimRewards(lp);
        uint256 second = rewards.claimRewards(lp);
        vm.stopPrank();

        assertEq(first, cap * 1e18); // first page = cap markets
        assertEq(second, 10 * 1e18); // remainder
        assertEq(token.balanceOf(lp), total * 1e18);
    }
}
