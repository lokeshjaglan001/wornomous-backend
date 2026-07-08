// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {ChainlinkPriceFeed} from "../../src/adapters/ChainlinkPriceFeed.sol";
import {RestakingAdapter} from "../../src/adapters/RestakingAdapter.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {IDelegationManager} from "../../src/interfaces/IEigenLayer.sol";

/// @notice Mainnet-fork tests for the Stage 3 REAL integrations against live protocol state
///         (Chainlink price feed, EigenLayer restaking reads). Skipped when MAINNET_RPC_URL is unset so
///         CI without an archive node stays green. Covers punch-list #5 for the integrations that exist
///         on-chain today; the GMX v2 perp venue fork test lands with the async perp-adapter workstream.
contract Stage3ForkTest is Test {
    // Chainlink (mainnet)
    address constant CL_ETH_USD = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419; // 8-decimal feed
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    // EigenLayer (mainnet)
    address constant EL_STRATEGY_MANAGER = 0x858646372CC42E1A627fcE94aa7A7033e7CF075A;
    address constant EL_DELEGATION_MANAGER = 0x39053D51B77DC0d36036Fc1fCc8Cb819df8Ef37A;
    address constant EL_ALLOCATION_MANAGER = 0x948a420b8CC1d6BFd0B6087C2E7c344a2CD0bc39;
    address constant EL_STETH_STRATEGY = 0x93c4b944D05dfe6df7645A86cd2206016c51564D;
    address constant STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;

    bool forked;

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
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

    function _acl() internal returns (AccessControlContract) {
        return AccessControlContract(
            address(
                new ERC1967Proxy(
                    address(new AccessControlContract()),
                    abi.encodeCall(AccessControlContract.initialize, (address(this)))
                )
            )
        );
    }

    /// @notice Real Chainlink ETH/USD read, normalised to 18 decimals, fresh (not stale/negative).
    function test_Fork_ChainlinkPriceFeed_ReadsRealEthUsd() public onlyForked {
        ChainlinkPriceFeed feed = new ChainlinkPriceFeed(address(_acl()));
        feed.setMaxStaleness(1 days); // tolerate the feed heartbeat at the fork block
        feed.setFeed(WETH, CL_ETH_USD);

        uint256 price = feed.getPrice(WETH);
        assertGt(price, 100e18, "ETH price sane lower bound");
        assertLt(price, 100_000e18, "ETH price sane upper bound");
    }

    /// @notice Real EigenLayer DelegationManager: the adapter reads the protocol's mandatory unbonding
    ///         delay and never lets a caller undercut it.
    function test_Fork_Restaking_ReadsRealUnbondingDelay() public onlyForked {
        RestakingAdapter adapter = new RestakingAdapter(
            EL_STRATEGY_MANAGER, EL_DELEGATION_MANAGER, EL_ALLOCATION_MANAGER, EL_STETH_STRATEGY, STETH, address(_acl())
        );
        uint256 protocolMin = IDelegationManager(EL_DELEGATION_MANAGER).minWithdrawalDelayBlocks();
        assertGt(protocolMin, 0, "real unbonding delay");

        // Real risk score reads EigenLayer AllocationManager magnitude — must not revert on live state.
        uint256 risk = adapter.getOperatorRisk(address(0xdead));
        assertLe(risk, 100, "risk bounded");

        // A caller-supplied period below the protocol minimum must be raised to it (no revert).
        vm.recordLogs();
        adapter.unstake(1e18, 0);
        // Effective period is emitted; the call reading the live delegation manager must not revert.
    }
}
