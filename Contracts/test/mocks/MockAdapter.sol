// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IProtocolAdapter} from "../../src/interfaces/IProtocolAdapter.sol";

interface IMintable {
    function mint(address to, uint256 amount) external;
}

/// @notice Configurable IProtocolAdapter stand-in. `rate` is 1e18-scaled (1e18 == 1:1).
///         `executeAdapter` mints `amountOut` of `tokenOut` to the caller (Router/Vault) to
///         simulate a settled swap/strategy without an external protocol.
contract MockAdapter is IProtocolAdapter {
    uint256 public rate; // 1e18-scaled output-per-input
    bool public shouldRevert;
    uint256 public riskScore;

    uint256 internal constant WAD = 1e18;

    constructor(uint256 rate_) {
        rate = rate_;
    }

    function setRate(uint256 rate_) external {
        rate = rate_;
    }

    function setShouldRevert(bool v) external {
        shouldRevert = v;
    }

    function setRiskScore(uint256 v) external {
        riskScore = v;
    }

    function _amountOut(uint256 amountIn) internal view returns (uint256) {
        return (amountIn * rate) / WAD;
    }

    function getQuote(bytes calldata params) external view returns (uint256 estimatedOut) {
        (,, uint256 amountIn) = abi.decode(params, (address, address, uint256));
        return _amountOut(amountIn);
    }

    function buildTx(bytes calldata) external view returns (address target, bytes memory callData) {
        return (address(this), "");
    }

    /// @param params abi.encode(address tokenIn, address tokenOut, uint256 amountIn)
    function executeAdapter(bytes calldata params) external returns (uint256 amountOut) {
        if (shouldRevert) revert("MockAdapter: forced revert");
        (, address tokenOut, uint256 amountIn) = abi.decode(params, (address, address, uint256));
        amountOut = _amountOut(amountIn);
        IMintable(tokenOut).mint(msg.sender, amountOut);
    }

    function getPositions(address) external pure returns (bytes memory) {
        return "";
    }

    function getRiskScore() external view returns (uint256) {
        return riskScore;
    }
}
