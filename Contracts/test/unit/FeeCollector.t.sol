// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract FeeCollectorTest is Test {
    AccessControlContract acl;
    FeeCollector feeCollector;
    MockERC20 token;

    address admin = makeAddr("admin");
    address treasury = makeAddr("treasury");
    address collector = makeAddr("collector"); // an authorized core contract/adapter
    address r1 = makeAddr("r1");
    address r2 = makeAddr("r2");

    bytes32 constant MODULE = keccak256("SWAP");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        feeCollector = FeeCollector(
            address(new ERC1967Proxy(address(new FeeCollector()), abi.encodeCall(FeeCollector.initialize, (address(acl), treasury))))
        );
        token = new MockERC20("Tok", "TOK", 18);
        vm.prank(admin);
        feeCollector.setAuthorizedCollector(collector, true);
    }

    function test_SetFeeSchedule_RevertsAboveMax() public {
        vm.prank(admin);
        vm.expectRevert();
        feeCollector.setFeeSchedule(MODULE, 1001); // > MAX_FEE_BPS (1000)
    }

    function test_SetFeeSchedule_Ok() public {
        vm.prank(admin);
        feeCollector.setFeeSchedule(MODULE, 30);
        assertEq(feeCollector.getFeeSchedule(MODULE), 30);
    }

    function test_CollectFee_IncrementsBalance() public {
        token.mint(collector, 1_000e18);
        vm.startPrank(collector);
        token.approve(address(feeCollector), 1_000e18);
        feeCollector.collectFee(MODULE, address(token), 1_000e18);
        vm.stopPrank();
        assertEq(feeCollector.accumulatedFees(address(token)), 1_000e18);
    }

    function test_CollectFee_RevertsUnauthorized() public {
        token.mint(r1, 100e18);
        vm.startPrank(r1);
        token.approve(address(feeCollector), 100e18);
        vm.expectRevert();
        feeCollector.collectFee(MODULE, address(token), 100e18);
        vm.stopPrank();
    }

    function _seedFees(uint256 amount) internal {
        token.mint(collector, amount);
        vm.startPrank(collector);
        token.approve(address(feeCollector), amount);
        feeCollector.collectFee(MODULE, address(token), amount);
        vm.stopPrank();
    }

    function test_DistributeFees_RevertsBadShares() public {
        _seedFees(1_000e18);
        address[] memory rs = new address[](2);
        uint256[] memory shares = new uint256[](2);
        rs[0] = r1;
        rs[1] = r2;
        shares[0] = 6000;
        shares[1] = 3000; // sums 9000 != 10000
        vm.prank(admin);
        vm.expectRevert();
        feeCollector.distributeFees(address(token), rs, shares);
    }

    function test_DistributeFees_SplitsCorrectly() public {
        _seedFees(1_000e18);
        address[] memory rs = new address[](2);
        uint256[] memory shares = new uint256[](2);
        rs[0] = r1;
        rs[1] = r2;
        shares[0] = 7000;
        shares[1] = 3000;
        vm.prank(admin);
        feeCollector.distributeFees(address(token), rs, shares);
        assertEq(token.balanceOf(r1), 700e18);
        assertEq(token.balanceOf(r2), 300e18);
        assertEq(feeCollector.accumulatedFees(address(token)), 0);
    }

    function test_WithdrawAccumulated_OnlyTreasury() public {
        _seedFees(1_000e18);
        vm.prank(r1);
        vm.expectRevert();
        feeCollector.withdrawAccumulatedFees(address(token), r1);

        vm.prank(treasury);
        feeCollector.withdrawAccumulatedFees(address(token), treasury);
        assertEq(token.balanceOf(treasury), 1_000e18);
    }
}
