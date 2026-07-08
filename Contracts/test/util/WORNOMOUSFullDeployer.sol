// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSStage2Stack} from "./WORNOMOUSStage2Deployer.sol";
import {PerpetualContract} from "../../src/derivatives/PerpetualContract.sol";
import {OptionsContract} from "../../src/derivatives/OptionsContract.sol";
import {IdentityContract} from "../../src/core/IdentityContract.sol";
import {LiquidationKeeperContract} from "../../src/core/LiquidationKeeperContract.sol";

/// @notice Deploys the ENTIRE system (Stage 1 + 2 + 3) in one shared deployment and wires all
///         cross-stage roles. Used by the full-system integration test.
contract WORNOMOUSFullStack is WORNOMOUSStage2Stack {
    PerpetualContract public perpetual;
    OptionsContract public options;
    IdentityContract public identity;
    LiquidationKeeperContract public liquidationKeeper;

    function deployFullSystem(address admin, IEntryPoint entryPoint) public {
        deployStage2(admin, entryPoint); // Stage 1 + 2 (stack holds ADMIN; admin EOA also granted)

        perpetual = PerpetualContract(
            payable(
                _proxy(
                    address(new PerpetualContract()),
                    abi.encodeCall(PerpetualContract.initialize, (address(acl), address(registry), address(feeCollector)))
                )
            )
        );
        options = OptionsContract(
            _proxy(
                address(new OptionsContract()),
                abi.encodeCall(OptionsContract.initialize, (address(acl), address(registry), address(feeCollector), address(settlement)))
            )
        );
        identity = IdentityContract(
            _proxy(address(new IdentityContract()), abi.encodeCall(IdentityContract.initialize, (address(acl))))
        );
        liquidationKeeper = LiquidationKeeperContract(
            _proxy(
                address(new LiquidationKeeperContract()),
                abi.encodeCall(LiquidationKeeperContract.initialize, (address(acl), address(registry), address(perpetual)))
            )
        );

        // Stage 3 role wiring (stack still holds ADMIN_ROLE from Stage 1 init).
        options.setEscrow(address(escrow));
        acl.grantRole(acl.EXECUTOR_ROLE(), address(options)); // Settlement.distribute
        acl.grantRole(acl.AUTOMATION_ROLE(), address(options)); // Escrow.release
        acl.grantRole(acl.AUTOMATION_ROLE(), address(liquidationKeeper)); // Perp.liquidate
        feeCollector.setAuthorizedCollector(address(perpetual), true);
    }
}
