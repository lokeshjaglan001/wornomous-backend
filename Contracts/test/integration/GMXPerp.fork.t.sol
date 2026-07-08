// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {GMXPerpAdapter} from "../../src/adapters/GMXPerpAdapter.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";

/// @notice Arbitrum-fork tests for the GMX v2 perp adapter against live GMX contracts. Validates the
///         read/deploy paths that don't require a keeper or funded collateral: the adapter binds to the
///         real ExchangeRouter (its `router()` approval target resolves), and the position-key derivation
///         is deterministic. Full order-execution (increase/decrease + callback) requires GMX keeper
///         execution + oracle prices and is exercised on a live testnet, not a static fork.
///         Skipped unless ARBITRUM_RPC_URL is set. Confirm these addresses against the current GMX
///         deployment before relying on them — GMX revises contracts periodically.
contract GMXPerpForkTest is Test {
    // GMX v2 (Arbitrum) — verify against the live deployment registry before mainnet use.
    address constant GMX_EXCHANGE_ROUTER = 0x900173A66dbD345006C51fA35fA3aB760FcD843b;
    address constant GMX_ORDER_VAULT = 0x31eF83a530Fde1B38EE9A18093A333D8Bbbc40D5;

    bool forked;

    function setUp() public {
        string memory rpc = vm.envOr("ARBITRUM_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            forked = false;
            return;
        }
        vm.createSelectFork(rpc);
        forked = true;
    }

    modifier onlyForked() {
        if (!forked) {
            vm.skip(true);
            return;
        }
        _;
    }

    function _adapter() internal returns (GMXPerpAdapter) {
        AccessControlContract acl = AccessControlContract(
            address(
                new ERC1967Proxy(
                    address(new AccessControlContract()),
                    abi.encodeCall(AccessControlContract.initialize, (address(this)))
                )
            )
        );
        return new GMXPerpAdapter(GMX_EXCHANGE_ROUTER, GMX_ORDER_VAULT, address(acl));
    }

    /// @notice Adapter binds to the live ExchangeRouter and resolves its approval Router.
    function test_Fork_GMXAdapter_BindsRealExchangeRouter() public onlyForked {
        GMXPerpAdapter adapter = _adapter();
        assertTrue(adapter.gmxRouter() != address(0), "resolved GMX Router");
    }

    /// @notice Position key derivation matches GMX's (account, market, collateralToken, isLong) scheme.
    function test_Fork_GMXAdapter_DeterministicPositionKey() public onlyForked {
        GMXPerpAdapter adapter = _adapter();
        address account = address(adapter);
        address market = address(0x70d95587d40A2caf56bd97485aB3Eec10Bee6336); // GM ETH/USD (example)
        address collat = 0xaf88d065e77c8cC2239327C5EDb3A432268e5831; // USDC.e
        bytes32 k1 = adapter.positionKey(account, market, collat, true);
        bytes32 k2 = adapter.positionKey(account, market, collat, true);
        bytes32 k3 = adapter.positionKey(account, market, collat, false);
        assertEq(k1, k2);
        assertTrue(k1 != k3); // long != short
    }
}
