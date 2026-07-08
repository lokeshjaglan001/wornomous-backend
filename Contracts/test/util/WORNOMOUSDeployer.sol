// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {Registry} from "../../src/core/Registry.sol";
import {RouterContract} from "../../src/core/RouterContract.sol";
import {VaultContract} from "../../src/core/VaultContract.sol";
import {EscrowContract} from "../../src/core/EscrowContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {TreasuryContract} from "../../src/core/TreasuryContract.sol";
import {FeeCollector} from "../../src/core/FeeCollector.sol";

/// @notice Deploys the full Stage 1 proxied stack in dependency order. Shared by unit,
///         integration tests, and the deployment script logic.
contract WORNOMOUSStack {
    AccessControlContract public acl;
    Registry public registry;
    RouterContract public router;
    EscrowContract public escrow;
    SettlementContract public settlement;
    TreasuryContract public treasury;
    FeeCollector public feeCollector;

    function _proxy(address impl, bytes memory initData) internal returns (address) {
        return address(new ERC1967Proxy(impl, initData));
    }

    /// @dev Deploys everything except VaultContract (which needs a concrete asset — deploy per-test).
    function deployStage1(address admin, uint256 msigThreshold, uint256 requiredConfs) public {
        acl = AccessControlContract(
            _proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin)))
        );

        registry = Registry(
            _proxy(address(new Registry()), abi.encodeCall(Registry.initialize, (address(acl))))
        );

        router = RouterContract(
            _proxy(
                address(new RouterContract()),
                abi.encodeCall(RouterContract.initialize, (address(acl), address(registry)))
            )
        );

        escrow = EscrowContract(
            _proxy(address(new EscrowContract()), abi.encodeCall(EscrowContract.initialize, (address(acl))))
        );

        settlement = SettlementContract(
            _proxy(address(new SettlementContract()), abi.encodeCall(SettlementContract.initialize, (address(acl))))
        );

        treasury = TreasuryContract(
            _proxy(
                address(new TreasuryContract()),
                abi.encodeCall(TreasuryContract.initialize, (address(acl), msigThreshold, requiredConfs))
            )
        );

        feeCollector = FeeCollector(
            _proxy(
                address(new FeeCollector()),
                abi.encodeCall(FeeCollector.initialize, (address(acl), address(treasury)))
            )
        );
    }

    function deployVault(address admin, IERC20 asset, string memory name, string memory symbol)
        public
        returns (VaultContract vault)
    {
        vault = VaultContract(
            _proxy(
                address(new VaultContract()),
                abi.encodeCall(VaultContract.initialize, (address(acl), asset, name, symbol))
            )
        );
        admin; // admin roles are granted separately by the caller
    }
}
