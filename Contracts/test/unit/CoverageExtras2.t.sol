// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {MockAdapter} from "../mocks/MockAdapter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract CoverageExtras2Test is Test {
    AccessControlContract acl;
    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
    address automation = makeAddr("automation");
    address user = makeAddr("user");
    address payee = makeAddr("payee");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        bytes32 execRole = acl.EXECUTOR_ROLE();
        bytes32 autoRole = acl.AUTOMATION_ROLE();
        vm.startPrank(admin);
        acl.grantRole(execRole, executor);
        acl.grantRole(autoRole, automation);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ Settlement
    function _settlement() internal returns (SettlementContract s) {
        s = SettlementContract(
            address(new ERC1967Proxy(address(new SettlementContract()), abi.encodeCall(SettlementContract.initialize, (address(acl)))))
        );
    }

    function test_Settlement_ComputePayout() public {
        SettlementContract s = _settlement();
        address[] memory users = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        users[0] = user;
        users[1] = payee;
        amounts[0] = 1;
        amounts[1] = 2;
        (address[] memory ou, uint256[] memory oa) = s.computePayout(keccak256("x"), users, amounts);
        assertEq(ou.length, 2);
        assertEq(oa[1], 2);
    }

    function test_Settlement_ComputePayoutMismatchReverts() public {
        SettlementContract s = _settlement();
        address[] memory users = new address[](2);
        uint256[] memory amounts = new uint256[](1);
        vm.expectRevert();
        s.computePayout(keccak256("x"), users, amounts);
    }

    function test_Settlement_ComputePayoutZeroReverts() public {
        SettlementContract s = _settlement();
        address[] memory users = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        users[0] = user;
        amounts[0] = 0;
        vm.expectRevert();
        s.computePayout(keccak256("x"), users, amounts);
    }

    function test_Settlement_DistributeMismatchReverts() public {
        SettlementContract s = _settlement();
        MockERC20 t = new MockERC20("T", "T", 18);
        address[] memory users = new address[](2);
        uint256[] memory amounts = new uint256[](1);
        vm.prank(executor);
        vm.expectRevert();
        s.distribute(keccak256("x"), address(t), users, amounts);
    }

    function test_Settlement_DistributeTokenMismatchReverts() public {
        SettlementContract s = _settlement();
        MockERC20 t1 = new MockERC20("T1", "T1", 18);
        MockERC20 t2 = new MockERC20("T2", "T2", 18);
        address[] memory users = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        users[0] = user;
        amounts[0] = 5;
        bytes32 id = keccak256("id");
        vm.startPrank(executor);
        s.distribute(id, address(t1), users, amounts);
        vm.expectRevert(); // different token for same id
        s.distribute(id, address(t2), users, amounts);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ Treasury
    function _treasury() internal returns (TreasuryContract t) {
        t = TreasuryContract(
            address(new ERC1967Proxy(address(new TreasuryContract()), abi.encodeCall(TreasuryContract.initialize, (address(acl), 1_000e18, 2))))
        );
    }

    function test_Treasury_NativeDepositAndWithdraw() public {
        TreasuryContract t = _treasury();
        vm.deal(address(this), 5 ether);
        t.deposit{value: 5 ether}();

        uint256 unlock = block.timestamp + 1 days;
        vm.prank(admin);
        bytes32 id = t.scheduleWithdrawal(address(0), payee, 1 ether, unlock);
        vm.warp(unlock);
        t.executeWithdrawal(id);
        assertEq(payee.balance, 1 ether);
    }

    function test_Treasury_Policy() public {
        TreasuryContract t = _treasury();
        TreasuryContract.PolicyParams memory p =
            TreasuryContract.PolicyParams({maxSingleWithdrawal: 1e18, rebalanceThresholdBps: 100, active: true});
        bytes32 pid = keccak256("policy");
        vm.prank(admin);
        t.setPolicy(pid, p);
        vm.prank(automation);
        t.executePolicy(pid);
    }

    function test_Treasury_ExecuteInactivePolicyReverts() public {
        TreasuryContract t = _treasury();
        vm.prank(automation);
        vm.expectRevert();
        t.executePolicy(keccak256("missing"));
    }

    // ------------------------------------------------------------------ Vault
    function _vault(Registry reg, MockERC20 asset) internal returns (VaultContract v) {
        v = VaultContract(
            address(new ERC1967Proxy(address(new VaultContract()), abi.encodeCall(VaultContract.initialize, (address(acl), IERC20(address(asset)), "V", "V"))))
        );
        vm.prank(admin);
        v.setRegistry(address(reg));
    }

    function test_Vault_MintWithdrawPauseToggle() public {
        Registry reg = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        MockERC20 asset = new MockERC20("A", "A", 18);
        VaultContract v = _vault(reg, asset);

        asset.mint(user, 1_000e18);
        vm.startPrank(user);
        asset.approve(address(v), 1_000e18);
        uint256 assetsIn = v.mint(500e18, user); // mint shares
        assertGt(assetsIn, 0);
        v.withdraw(100e18, user, user); // withdraw assets
        vm.stopPrank();

        vm.startPrank(admin);
        v.setRebalanceTolerance(250);
        assertEq(v.rebalanceToleranceBps(), 250);
        v.pause();
        v.unpause();
        vm.stopPrank();
    }

    function test_Vault_RebalanceZeroAmountNoTransfer() public {
        Registry reg = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        MockERC20 asset = new MockERC20("A", "A", 18);
        MockAdapter adp = new MockAdapter(1e18);
        bytes32 pid = keccak256("STRAT");
        vm.prank(admin);
        reg.registerAdapter(pid, address(adp), 1);
        VaultContract v = _vault(reg, asset);

        // seed vault with a deposit
        asset.mint(user, 1_000e18);
        vm.startPrank(user);
        asset.approve(address(v), 1_000e18);
        v.deposit(1_000e18, user);
        vm.stopPrank();

        // rebalance with amount == 0: no asset transfer branch, value preserved
        uint256 before = v.totalAssets();
        bytes memory data = abi.encode(pid, uint256(0), abi.encode(address(asset), address(asset), uint256(0)));
        vm.prank(executor);
        v.rebalance(data);
        assertEq(v.totalAssets(), before);
    }

    function test_Vault_RebalanceLossWithinTolerance() public {
        Registry reg = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        MockERC20 asset = new MockERC20("A", "A", 18);
        MockAdapter adp = new MockAdapter(1e18);
        bytes32 pid = keccak256("STRAT");
        vm.prank(admin);
        reg.registerAdapter(pid, address(adp), 1);
        VaultContract v = _vault(reg, asset);

        asset.mint(user, 1_000e18);
        vm.startPrank(user);
        asset.approve(address(v), 1_000e18);
        v.deposit(1_000e18, user);
        vm.stopPrank();

        // Move 100 out, mint back 99.5 (rate 0.995): 0.5/1000 = 0.05% loss < 1% tolerance -> ok.
        adp.setRate(0.995e18);
        uint256 before = v.totalAssets();
        bytes memory data = abi.encode(pid, uint256(100e18), abi.encode(address(asset), address(asset), uint256(100e18)));
        vm.prank(executor);
        v.rebalance(data);
        assertLt(v.totalAssets(), before); // small loss accepted, no revert
    }

    function test_Vault_SetRegistryZeroReverts() public {
        Registry reg = Registry(
            address(new ERC1967Proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl)))))
        );
        MockERC20 asset = new MockERC20("A", "A", 18);
        VaultContract v = _vault(reg, asset);
        vm.prank(admin);
        vm.expectRevert();
        v.setRegistry(address(0));
    }

    function test_Vault_RebalanceNoRegistryReverts() public {
        MockERC20 asset = new MockERC20("A", "A", 18);
        VaultContract v = VaultContract(
            address(new ERC1967Proxy(address(new VaultContract()), abi.encodeCall(VaultContract.initialize, (address(acl), IERC20(address(asset)), "V", "V"))))
        );
        // registry not set
        vm.prank(executor);
        vm.expectRevert();
        v.rebalance(abi.encode(keccak256("p"), uint256(1), bytes("")));
    }
}
