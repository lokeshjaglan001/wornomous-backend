// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";

import {WORNOMOUSStack} from "./WORNOMOUSDeployer.sol";
import {LMSRPricingModule} from "../../src/core/LMSRPricingModule.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {PredictionMarketContract} from "../../src/core/PredictionMarketContract.sol";
import {RewardsContract} from "../../src/core/RewardsContract.sol";
import {WalletFactory} from "../../src/wallet/WalletFactory.sol";

/// @notice Deploys Stage 2 on top of the Stage 1 stack and wires every cross-contract role/allowlist.
contract WORNOMOUSStage2Stack is WORNOMOUSStack {
    LMSRPricingModule public pricingModule;
    OracleAdapterContract public oracleAdapter;
    PredictionMarketContract public predictionMarket;
    RewardsContract public rewards;
    WalletFactory public walletFactory;

    function deployStage2(address admin, IEntryPoint entryPoint) public {
        // Deploy Stage 1 with THIS stack as admin so it can wire all cross-contract roles, then hand
        // ADMIN_ROLE to the real admin EOA at the end.
        deployStage1(address(this), 1_000_000e18, 2);

        pricingModule = new LMSRPricingModule();

        oracleAdapter = OracleAdapterContract(
            _proxy(
                address(new OracleAdapterContract()),
                abi.encodeCall(OracleAdapterContract.initialize, (address(acl), address(registry)))
            )
        );

        predictionMarket = PredictionMarketContract(
            _proxy(
                address(new PredictionMarketContract()),
                abi.encodeCall(
                    PredictionMarketContract.initialize,
                    (address(acl), address(escrow), address(settlement), address(oracleAdapter), address(feeCollector))
                )
            )
        );

        rewards = RewardsContract(
            _proxy(address(new RewardsContract()), abi.encodeCall(RewardsContract.initialize, (address(acl))))
        );

        walletFactory = new WalletFactory(entryPoint, address(acl));

        _wireStage2Roles();

        // Hand admin authority to the real admin EOA.
        acl.grantRole(acl.DEFAULT_ADMIN_ROLE(), admin);
        acl.grantRole(acl.ADMIN_ROLE(), admin);
    }

    /// @dev PredictionMarket is a trusted core contract: it needs EXECUTOR_ROLE (Settlement.distribute),
    ///      AUTOMATION_ROLE (Escrow.release on dispute close), DISPUTE_ROLE (Escrow.extendDispute — it is
    ///      the dispute module; narrow role, NOT blanket ADMIN), and to be an authorized fee collector +
    ///      the trusted oracle/rewards caller.
    function _wireStage2Roles() internal {
        acl.grantRole(acl.EXECUTOR_ROLE(), address(predictionMarket));
        acl.grantRole(acl.AUTOMATION_ROLE(), address(predictionMarket));
        acl.grantRole(acl.DISPUTE_ROLE(), address(predictionMarket));
        feeCollector.setAuthorizedCollector(address(predictionMarket), true);
        oracleAdapter.setPredictionMarket(address(predictionMarket));
        rewards.setPredictionMarket(address(predictionMarket));
    }
}
