// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {WORNOMOUSStack} from "../util/WORNOMOUSDeployer.sol";
import {PerpetualContract} from "../../src/derivatives/PerpetualContract.sol";
import {LiquidationKeeperContract} from "../../src/core/LiquidationKeeperContract.sol";
import {IPerpMarket} from "../../src/interfaces/IPerpMarket.sol";
import {MockPerpVenue} from "../mocks/MockStage3.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract LiquidationKeeperContractTest is Test {
    WORNOMOUSStack stack;
    PerpetualContract perp;
    LiquidationKeeperContract keeperC;
    MockPerpVenue venue;
    MockERC20 rewardToken;
    MockERC20 collateral;

    address user = makeAddr("user");
    address keeper = makeAddr("keeper");
    address market = makeAddr("market");
    bytes32 PERP;

    function setUp() public {
        stack = new WORNOMOUSStack();
        stack.deployStage1(address(this), 1_000e18, 2);
        perp = PerpetualContract(
            payable(address(new ERC1967Proxy(address(new PerpetualContract()), abi.encodeCall(PerpetualContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()))))))
        );
        keeperC = LiquidationKeeperContract(
            address(new ERC1967Proxy(address(new LiquidationKeeperContract()), abi.encodeCall(LiquidationKeeperContract.initialize, (address(stack.acl()), address(stack.registry()), address(perp)))))
        );
        venue = new MockPerpVenue();
        rewardToken = new MockERC20("Rwd", "RWD", 18);
        collateral = new MockERC20("USDC", "USDC", 6);

        stack.registry().registerAdapter(perp.PERP_VENUE(), address(venue), 1);
        // The keeper CONTRACT forwards perp.liquidate -> needs AUTOMATION_ROLE.
        stack.acl().grantRole(stack.acl().AUTOMATION_ROLE(), address(keeperC));
        PERP = keeperC.PERP();
        keeperC.setKeeperConfig(address(rewardToken), 5e18);
        rewardToken.mint(address(keeperC), 1_000e18);
    }

    function _openExec() internal returns (bytes32 pid, bytes32 posKey) {
        collateral.mint(user, 100e6);
        vm.startPrank(user);
        collateral.approve(address(perp), 100e6);
        pid = perp.openPosition(IPerpMarket.OpenOrder(market, address(collateral), 100e6, 0, 300e6, 0, 0), 3);
        vm.stopPrank();
        venue.execute(venue.lastOrderKey(), 0); // keeper executes increase -> Open
        posKey = venue.positionKey(address(perp), market, address(collateral), true);
    }

    function _status(bytes32 pid) internal view returns (PerpetualContract.Status s) {
        (,,,,,,, s) = perp.positions(pid);
    }

    function test_CheckLiquidatable_RoutesToPerp() public {
        (bytes32 pid, bytes32 posKey) = _openExec();
        assertFalse(keeperC.checkLiquidatable(pid, PERP));
        venue.setLiquidatable(posKey, true);
        assertTrue(keeperC.checkLiquidatable(pid, PERP));
    }

    function test_Execute_RevertsIfHealthy() public {
        (bytes32 pid,) = _openExec();
        vm.prank(keeper);
        vm.expectRevert();
        keeperC.executeLiquidation(pid, PERP);
    }

    function test_Execute_PaysKeeperReward() public {
        (bytes32 pid, bytes32 posKey) = _openExec();
        venue.setLiquidatable(posKey, true);

        vm.prank(keeper);
        uint256 reward = keeperC.executeLiquidation(pid, PERP);
        assertEq(reward, 5e18);
        assertEq(rewardToken.balanceOf(keeper), 5e18);
        // Liquidation order submitted -> position PendingClose; venue execution finalizes it.
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.PendingClose));
        venue.execute(venue.lastOrderKey(), 0);
        assertEq(uint256(_status(pid)), uint256(PerpetualContract.Status.Closed));
    }

    function test_Execute_HealthyNoFundsMove() public {
        (bytes32 pid,) = _openExec();
        uint256 balBefore = rewardToken.balanceOf(address(keeperC));
        vm.prank(keeper);
        vm.expectRevert();
        keeperC.executeLiquidation(pid, PERP);
        assertEq(rewardToken.balanceOf(address(keeperC)), balBefore); // no reward paid
    }
}
