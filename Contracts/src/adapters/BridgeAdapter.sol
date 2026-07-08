// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {ITokenMessenger} from "../interfaces/IExternalProtocols.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title BridgeAdapter
/// @notice Wraps Circle CCTP (`TokenMessenger.depositForBurn`) for USDC-only cross-chain transfer.
/// @dev CCTP is chosen for Stage 1 as the simplest, most audited bridging primitive. Additional
///      bridges (LayerZero, Across, etc.) are a Stage 2+ Registry addition — a new adapter, not a
///      rewrite of this one. Bridges are asynchronous: this only burns on the source chain; the
///      mint on the destination is completed off-chain via Circle's attestation service.
contract BridgeAdapter is IProtocolAdapter {
    using SafeERC20 for IERC20;

    ITokenMessenger public immutable tokenMessenger;
    address public immutable usdc;

    struct BridgeArgs {
        uint256 amount;
        uint32 destinationDomain;
        bytes32 mintRecipient; // dst address, left-padded to bytes32
    }

    constructor(address tokenMessenger_, address usdc_) {
        if (tokenMessenger_ == address(0) || usdc_ == address(0)) revert SafeExecution.ZeroAddress();
        tokenMessenger = ITokenMessenger(tokenMessenger_);
        usdc = usdc_;
    }

    function getQuote(bytes calldata params) external pure returns (uint256 estimatedOut) {
        BridgeArgs memory a = abi.decode(params, (BridgeArgs));
        return a.amount; // CCTP is 1:1 (no bridge fee on the burn)
    }

    function buildTx(bytes calldata params) external view returns (address target, bytes memory callData) {
        BridgeArgs memory a = abi.decode(params, (BridgeArgs));
        return (
            address(tokenMessenger),
            abi.encodeCall(
                ITokenMessenger.depositForBurn, (a.amount, a.destinationDomain, a.mintRecipient, usdc)
            )
        );
    }

    /// @dev USDC must already be held by this adapter (RouterContract forwards it before calling).
    function executeAdapter(bytes calldata params) external returns (uint256 amountOut) {
        BridgeArgs memory a = abi.decode(params, (BridgeArgs));
        if (a.amount == 0) revert SafeExecution.ZeroAmount();

        IERC20(usdc).forceApprove(address(tokenMessenger), a.amount);
        // CCTP nonce is tracked off-chain via Circle's attestation service, not needed on-chain.
        // slither-disable-next-line unused-return
        tokenMessenger.depositForBurn(a.amount, a.destinationDomain, a.mintRecipient, usdc);
        return a.amount;
    }

    function getPositions(address) external pure returns (bytes memory) {
        return ""; // in-flight transfers are tracked off-chain by CCTP nonce
    }

    function getRiskScore() external pure returns (uint256) {
        return 15; // low: native burn-and-mint, no wrapped-asset liquidity risk
    }
}
