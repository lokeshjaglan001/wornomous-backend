// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract VaultContractTest is Test {
    AccessControlContract acl;
    Registry registry;
    VaultContract vault;
    MockAdapter adapter;
    MockERC20 asset;

    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
    address user = makeAddr("user");
    bytes32 constant PID = keccak256("STRAT");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        registry = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        asset = new MockERC20("Asset", "AST", 18);
        vault = VaultContract(
            address(new ERC1967Proxy(address(new VaultContract()), abi.encodeCall(VaultContract.initialize, (address(acl), IERC20(address(asset)), "Vault Share", "vAST"))))
        );
        adapter = new MockAdapter(1e18);

        vm.startPrank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
        vault.setRegistry(address(registry));
        acl.grantRole(acl.EXECUTOR_ROLE(), executor);
        vm.stopPrank();
    }

    function _deposit(address who, uint256 amount) internal returns (uint256 shares) {
        asset.mint(who, amount);
        vm.startPrank(who);
        asset.approve(address(vault), amount);
        shares = vault.deposit(amount, who);
        vm.stopPrank();
    }

    function test_DepositWithdrawRoundTrip() public {
        uint256 shares = _deposit(user, 1_000e18);
        assertEq(vault.balanceOf(user), shares);

        vm.prank(user);
        uint256 assets = vault.redeem(shares, user, user);
        assertApproxEqAbs(assets, 1_000e18, 1);
    }

    function test_DepositRevertsWhenPaused() public {
        vm.prank(admin);
        vault.pause();
        asset.mint(user, 100);
        vm.startPrank(user);
        asset.approve(address(vault), 100);
        vm.expectRevert();
        vault.deposit(100, user);
        vm.stopPrank();
    }

    function test_Rebalance_RevertsWithoutExecutorRole() public {
        _deposit(user, 1_000e18);
        bytes memory data = abi.encode(PID, uint256(100e18), abi.encode(address(asset), address(asset), uint256(100e18)));
        vm.prank(user);
        vm.expectRevert();
        vault.rebalance(data);
    }

    function test_Rebalance_KeepsValue() public {
        _deposit(user, 1_000e18);
        uint256 before = vault.totalAssets();
        // rate 1:1 -> asset moved out then minted back, totalAssets unchanged
        bytes memory data = abi.encode(PID, uint256(100e18), abi.encode(address(asset), address(asset), uint256(100e18)));
        vm.prank(executor);
        vault.rebalance(data);
        assertEq(vault.totalAssets(), before);
    }

    function test_Rebalance_RevertsOnValueLoss() public {
        _deposit(user, 1_000e18);
        adapter.setRate(0); // mints nothing back -> assets destroyed
        bytes memory data = abi.encode(PID, uint256(100e18), abi.encode(address(asset), address(asset), uint256(100e18)));
        vm.prank(executor);
        vm.expectRevert();
        vault.rebalance(data);
    }

    function testFuzz_DepositWithdraw_NeverLosesValue(uint256 amount) public {
        amount = bound(amount, 1e6, 1e30);
        uint256 shares = _deposit(user, amount);
        vm.prank(user);
        uint256 assetsBack = vault.redeem(shares, user, user);
        // First depositor: exact round-trip within 1 wei rounding dust.
        assertGe(assetsBack + 1, amount);
        assertLe(assetsBack, amount);
    }
}
