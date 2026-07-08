// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSFullStack} from "../test/util/WORNOMOUSFullDeployer.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";

/// @dev Reuses the shared full-system wiring (WORNOMOUSFullStack) and, after handing ADMIN to the real
///      admin EOA, renounces its own residual DEFAULT_ADMIN_ROLE + ADMIN_ROLE so no stray on-chain
///      contract keeps admin authority. All wiring MUST run in this single external call: every
///      internal grantRole relies on msg.sender == address(this) holding ADMIN during setup, which is
///      only true inside one call frame (a broadcast re-attributes top-level calls to the EOA).
contract FullSystemDeployer is WORNOMOUSFullStack {
    function deployAndHandoff(address admin, IEntryPoint entryPoint) external {
        deployFullSystem(admin, entryPoint);
        acl.renounceRole(acl.DEFAULT_ADMIN_ROLE(), address(this));
        acl.renounceRole(acl.ADMIN_ROLE(), address(this));
    }
}

/// @title DeployFullSystem
/// @notice Deploys the entire WORNOMOUS stack (Stage 1 + 2 + 3) as impl+UUPS-proxy pairs and wires all
///         cross-stage roles, then hands ADMIN_ROLE/DEFAULT_ADMIN_ROLE to the configured admin EOA.
///         VaultContracts are per-asset and deployed separately (see DeployStage1 note).
/// @dev Env: PRIVATE_KEY (admin + broadcaster; falls back to msg.sender), ENTRY_POINT (defaults to the
///      canonical ERC-4337 EntryPoint v0.6). This lib vendors AA v0.6 (UserOperation, not Packed).
contract DeployFullSystem is Script {
    address internal constant ENTRYPOINT_V06 = 0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789;

    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address admin = pk != 0 ? vm.addr(pk) : msg.sender;
        address entryPoint = vm.envOr("ENTRY_POINT", ENTRYPOINT_V06);

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();

        FullSystemDeployer deployer = new FullSystemDeployer();
        deployer.deployAndHandoff(admin, IEntryPoint(entryPoint));

        // ponytail: dev/test collateral. MockERC20.mint is permissionless, so the backend can self-fund;
        // this pre-seeds admin. Drop this block for a real deployment (use the real collateral token).
        MockERC20 collateral = new MockERC20("Mock USD", "mUSD", 18);
        collateral.mint(admin, 1_000_000e18);

        vm.stopBroadcast();

        _log(deployer, admin, address(collateral));
    }

    function _log(FullSystemDeployer d, address admin, address collateral) internal view {
        console2.log("== admin (DEFAULT_ADMIN_ROLE + ADMIN_ROLE):", admin);
        console2.log("AccessControlContract:  ", address(d.acl()));
        console2.log("Registry:               ", address(d.registry()));
        console2.log("RouterContract:         ", address(d.router()));
        console2.log("EscrowContract:         ", address(d.escrow()));
        console2.log("SettlementContract:     ", address(d.settlement()));
        console2.log("TreasuryContract:       ", address(d.treasury()));
        console2.log("FeeCollector:           ", address(d.feeCollector()));
        console2.log("LMSRPricingModule:      ", address(d.pricingModule()));
        console2.log("OracleAdapterContract:  ", address(d.oracleAdapter()));
        console2.log("PredictionMarketContract:", address(d.predictionMarket()));
        console2.log("RewardsContract:        ", address(d.rewards()));
        console2.log("WalletFactory:          ", address(d.walletFactory()));
        console2.log("PerpetualContract:      ", address(d.perpetual()));
        console2.log("OptionsContract:        ", address(d.options()));
        console2.log("IdentityContract:       ", address(d.identity()));
        console2.log("LiquidationKeeperContract:", address(d.liquidationKeeper()));
        console2.log("MockCollateralToken:    ", collateral);
    }
}
