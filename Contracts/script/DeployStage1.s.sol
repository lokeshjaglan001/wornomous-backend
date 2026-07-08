// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {AccessControlContract} from "../src/core/AccessControlContract.sol";
import {Registry} from "../src/core/Registry.sol";
import {RouterContract} from "../src/core/RouterContract.sol";
import {EscrowContract} from "../src/core/EscrowContract.sol";
import {SettlementContract} from "../src/core/SettlementContract.sol";
import {TreasuryContract} from "../src/core/TreasuryContract.sol";
import {FeeCollector} from "../src/core/FeeCollector.sol";

/// @title DeployStage1
/// @notice Deploys the Stage 1 core stack as implementation + UUPS proxy pairs, in dependency
///         order: AccessControl -> Registry -> Router -> Escrow -> Settlement -> Treasury ->
///         FeeCollector. VaultContract is deployed per-asset separately.
contract DeployStage1 is Script {
    function run() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        address admin = pk != 0 ? vm.addr(pk) : msg.sender;

        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast();

        // 1. AccessControlContract (root of trust)
        AccessControlContract acl = AccessControlContract(
            _proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin)))
        );

        // 2. Registry
        Registry registry = Registry(
            _proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl))))
        );

        // 3. Router
        RouterContract router = RouterContract(
            _proxy(
                address(new RouterContract()),
                abi.encodeCall(RouterContract.initialize, (address(acl), address(registry)))
            )
        );

        // 4. Escrow
        EscrowContract escrow = EscrowContract(
            _proxy(address(new EscrowContract()), abi.encodeCall(EscrowContract.initialize, (address(acl))))
        );

        // 5. Settlement
        SettlementContract settlement = SettlementContract(
            _proxy(address(new SettlementContract()), abi.encodeCall(SettlementContract.initialize, (address(acl))))
        );

        // 6. Treasury (1M unit multi-sig threshold, 2 confirmations by default)
        TreasuryContract treasury = TreasuryContract(
            _proxy(
                address(new TreasuryContract()),
                abi.encodeCall(TreasuryContract.initialize, (address(acl), 1_000_000e18, 2))
            )
        );

        // 7. FeeCollector
        FeeCollector feeCollector = FeeCollector(
            _proxy(
                address(new FeeCollector()),
                abi.encodeCall(FeeCollector.initialize, (address(acl), address(treasury)))
            )
        );

        vm.stopBroadcast();

        console2.log("AccessControlContract:", address(acl));
        console2.log("Registry:            ", address(registry));
        console2.log("RouterContract:      ", address(router));
        console2.log("EscrowContract:      ", address(escrow));
        console2.log("SettlementContract:  ", address(settlement));
        console2.log("TreasuryContract:    ", address(treasury));
        console2.log("FeeCollector:        ", address(feeCollector));
    }

    function _proxy(address impl, bytes memory initData) internal returns (address) {
        return address(new ERC1967Proxy(impl, initData));
    }
}
