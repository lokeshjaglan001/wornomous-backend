// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {RestakingAdapter} from "../../src/adapters/RestakingAdapter.sol";
import {MockEigenLayer} from "../mocks/MockStage3.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract RestakingAdapterTest is Test {
    AccessControlContract acl;
    RestakingAdapter adapter;
    MockEigenLayer eigen;
    MockERC20 token;
    address strategy = makeAddr("strategy");
    address admin = address(this);
    address user = makeAddr("user");
    address operator = makeAddr("operator");
    address badOperator = makeAddr("badOperator");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        eigen = new MockEigenLayer();
        token = new MockERC20("Stake", "STK", 18);
        adapter = new RestakingAdapter(address(eigen), address(eigen), address(eigen), strategy, address(token), address(acl));
        adapter.setApprovedOperator(operator, true);
    }

    function test_Restake_RevertsUnapprovedOperator() public {
        token.mint(user, 100e18);
        vm.startPrank(user);
        token.approve(address(adapter), 100e18);
        vm.expectRevert();
        adapter.restake(badOperator, 100e18);
        vm.stopPrank();
    }

    function test_Restake_Succeeds() public {
        token.mint(user, 100e18);
        vm.startPrank(user);
        token.approve(address(adapter), 100e18);
        uint256 shares = adapter.restake(operator, 100e18);
        vm.stopPrank();
        assertEq(shares, 100e18);
        assertEq(eigen.delegatedTo(address(adapter)), operator);
    }

    function test_OperatorRisk_HigherWithSlashing() public {
        uint256 clean = adapter.getOperatorRisk(operator); // magnitude defaults to WAD -> no slashing
        eigen.setMagnitude(badOperator, 5e17); // half of WAD => half-slashed
        uint256 slashed = adapter.getOperatorRisk(badOperator);
        assertGt(slashed, clean);
        assertEq(slashed, 10 + 30); // BASE + (WAD-5e17)*60/WAD = 10 + 30, no concentration
    }

    function test_Unstake_SurfacesProtocolMinimum() public {
        // Ask for a too-short period; adapter must surface the protocol minimum instead.
        vm.expectEmit(true, false, false, true);
        emit RestakingAdapter.UnstakeInitiated(user, 10e18, eigen.delayBlocks());
        vm.prank(user);
        adapter.unstake(10e18, 1); // 1 < protocol min -> clamped up
    }

    function test_ImplementsIProtocolAdapter() public view {
        assertEq(adapter.getRiskScore(), 40);
    }
}
