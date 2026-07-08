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

/// @notice Drives random deposit/withdraw/rebalance sequences against the vault.
contract VaultHandler is Test {
    VaultContract public vault;
    MockERC20 public asset;
    address public executor;
    bytes32 public pid;
    address[] internal actors;

    constructor(VaultContract vault_, MockERC20 asset_, address executor_, bytes32 pid_) {
        vault = vault_;
        asset = asset_;
        executor = executor_;
        pid = pid_;
        for (uint256 i; i < 4; ++i) {
            actors.push(makeAddr(string(abi.encodePacked("actor", i))));
        }
    }

    function deposit(uint256 actorSeed, uint256 amount) external {
        address actor = actors[actorSeed % actors.length];
        amount = bound(amount, 1, 1e24);
        asset.mint(actor, amount);
        vm.startPrank(actor);
        asset.approve(address(vault), amount);
        vault.deposit(amount, actor);
        vm.stopPrank();
    }

    function withdraw(uint256 actorSeed, uint256 shares) external {
        address actor = actors[actorSeed % actors.length];
        uint256 bal = vault.balanceOf(actor);
        if (bal == 0) return;
        shares = bound(shares, 1, bal);
        vm.prank(actor);
        vault.redeem(shares, actor, actor);
    }

    function rebalance(uint256 amount) external {
        uint256 idle = asset.balanceOf(address(vault));
        if (idle == 0) return;
        amount = bound(amount, 1, idle);
        // rate is 1:1 -> value preserved
        bytes memory data = abi.encode(pid, amount, abi.encode(address(asset), address(asset), amount));
        vm.prank(executor);
        vault.rebalance(data);
    }
}

contract VaultInvariantTest is Test {
    AccessControlContract acl;
    Registry registry;
    VaultContract vault;
    MockAdapter adapter;
    MockERC20 asset;
    VaultHandler handler;

    address admin = makeAddr("admin");
    address executor = makeAddr("executor");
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
            address(new ERC1967Proxy(address(new VaultContract()), abi.encodeCall(VaultContract.initialize, (address(acl), IERC20(address(asset)), "V", "V"))))
        );
        adapter = new MockAdapter(1e18);
        vm.startPrank(admin);
        registry.registerAdapter(PID, address(adapter), 1);
        vault.setRegistry(address(registry));
        acl.grantRole(acl.EXECUTOR_ROLE(), executor);
        vm.stopPrank();

        handler = new VaultHandler(vault, asset, executor, PID);
        targetContract(address(handler));
    }

    /// @notice Implied asset value of all shares never exceeds real backing assets.
    function invariant_TotalSupplyNeverExceedsTotalAssetsValue() public view {
        uint256 impliedAssets = vault.convertToAssets(vault.totalSupply());
        assertLe(impliedAssets, vault.totalAssets());
    }
}
