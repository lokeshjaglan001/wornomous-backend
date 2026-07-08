// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {ILido} from "../interfaces/IExternalProtocols.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title LidoAdapter
/// @notice Wraps Lido `submit` for ETH staking. `executeAdapter` must be funded with native ETH
///         (msg.value) to stake; stETH is credited to the caller.
/// @dev stETH is a rebasing token — 1 wei rounding on `submit` is expected and documented by Lido.
contract LidoAdapter is IProtocolAdapter {
    ILido public immutable lido;

    constructor(address lido_) {
        if (lido_ == address(0)) revert SafeExecution.ZeroAddress();
        lido = ILido(lido_);
    }

    function getQuote(bytes calldata params) external pure returns (uint256 estimatedOut) {
        uint256 amountIn = abi.decode(params, (uint256));
        return amountIn; // ~1:1 ETH -> stETH at submit time
    }

    function buildTx(bytes calldata) external view returns (address target, bytes memory callData) {
        return (address(lido), abi.encodeCall(ILido.submit, (address(0))));
    }

    /// @dev Stakes this adapter's native ETH balance (funded by the caller beforehand, since the
    ///      shared IProtocolAdapter.executeAdapter is non-payable). stETH is minted to this adapter,
    ///      then forwarded to the caller.
    function executeAdapter(bytes calldata) external returns (uint256 amountOut) {
        uint256 ethBal = address(this).balance;
        // Intentional zero-amount guard (exact equality is correct for "no funds").
        // slither-disable-next-line incorrect-equality
        if (ethBal == 0) revert SafeExecution.ZeroAmount();
        // submit returns *shares*, not the stETH (rebased) amount — read the real stETH balance.
        // slither-disable-next-line unused-return
        lido.submit{value: ethBal}(address(0));
        amountOut = lido.balanceOf(address(this));
        _forwardStETH(msg.sender, amountOut);
    }

    function _forwardStETH(address to, uint256 amount) private {
        // stETH exposes ERC20 transfer via the same contract as ILido.
        (bool ok,) = address(lido).call(abi.encodeWithSignature("transfer(address,uint256)", to, amount));
        if (!ok) revert SafeExecution.InsufficientBalance(0, amount);
    }

    receive() external payable {} // accept ETH funding prior to executeAdapter

    function getPositions(address user) external view returns (bytes memory) {
        return abi.encode(lido.balanceOf(user)); // user's stETH balance
    }

    function getRiskScore() external pure returns (uint256) {
        return 25; // low-medium: liquid staking, validator/slashing + depeg risk
    }
}
