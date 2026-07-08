// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";

import {ChainlinkPriceFeed} from "../src/adapters/ChainlinkPriceFeed.sol";
import {GMXPerpAdapter} from "../src/adapters/GMXPerpAdapter.sol";
import {UMAOracleProvider} from "../src/adapters/oracle/UMAOracleProvider.sol";
import {ChainlinkOracleProvider} from "../src/adapters/oracle/ChainlinkOracleProvider.sol";

interface IRegistryAdmin {
    function registerAdapter(bytes32 protocolId, address adapter, uint8 version) external;
}

/// @title ConfigureStage3
/// @notice Post-deploy admin step (run by the ADMIN EOA, after DeployFullSystem): deploys the real
///         venue-level integrations and registers them in the Registry — analogous to deploying a Vault
///         per asset. Per-underlying Chainlink feeds, per-market oracle sources, and the GMX order
///         handler are wired here from env; per-market `OracleAdapter.setOracleSource(marketId, provider)`
///         and `ChainlinkPriceFeed.setFeed(underlying, feed)` for additional assets/markets remain
///         ongoing operator calls.
///
/// @dev Required env: PRIVATE_KEY (admin), ACL, REGISTRY, ORACLE_ADAPTER. Optional per integration:
///      GMX_EXCHANGE_ROUTER + GMX_ORDER_VAULT + GMX_ORDER_HANDLER; UMA_OO + UMA_BOND_TOKEN (+ UMA_LIVENESS).
///      Absent an optional group, that integration is skipped.
contract ConfigureStage3 is Script {
    bytes32 internal constant PRICE_FEED = keccak256("PRICE_FEED");
    bytes32 internal constant PERP_VENUE = keccak256("PERP_VENUE");

    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address acl = vm.envAddress("ACL");
        address registry = vm.envAddress("REGISTRY");
        address oracleAdapter = vm.envAddress("ORACLE_ADAPTER");

        vm.startBroadcast(pk);

        // 1. Options price feed (Chainlink). Register under PRICE_FEED; feeds set per underlying after.
        ChainlinkPriceFeed feed = new ChainlinkPriceFeed(acl);
        IRegistryAdmin(registry).registerAdapter(PRICE_FEED, address(feed), 1);
        console2.log("ChainlinkPriceFeed:      ", address(feed));

        // 2. Chainlink oracle provider (price-threshold markets). setOracleSource per market after.
        ChainlinkOracleProvider clProvider = new ChainlinkOracleProvider(oracleAdapter);
        console2.log("ChainlinkOracleProvider: ", address(clProvider));

        // 3. UMA oracle provider (arbitrary-event markets) — only if UMA env is present.
        address umaOO = vm.envOr("UMA_OO", address(0));
        if (umaOO != address(0)) {
            address bond = vm.envAddress("UMA_BOND_TOKEN");
            uint64 liveness = uint64(vm.envOr("UMA_LIVENESS", uint256(7200)));
            UMAOracleProvider umaProvider = new UMAOracleProvider(umaOO, bond, oracleAdapter, liveness);
            console2.log("UMAOracleProvider:       ", address(umaProvider));
        }

        // 4. GMX v2 perp venue — only if GMX env is present.
        address exchangeRouter = vm.envOr("GMX_EXCHANGE_ROUTER", address(0));
        if (exchangeRouter != address(0)) {
            address orderVault = vm.envAddress("GMX_ORDER_VAULT");
            address orderHandler = vm.envAddress("GMX_ORDER_HANDLER");
            GMXPerpAdapter gmx = new GMXPerpAdapter(exchangeRouter, orderVault, acl);
            gmx.setOrderHandler(orderHandler);
            IRegistryAdmin(registry).registerAdapter(PERP_VENUE, address(gmx), 1);
            console2.log("GMXPerpAdapter:          ", address(gmx));
        }

        vm.stopBroadcast();
    }
}
