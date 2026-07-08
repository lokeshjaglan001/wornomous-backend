// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {ISwapRouterV3} from "../interfaces/IExternalProtocols.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title UniswapAdapter
/// @notice Wraps Uniswap V3 `SwapRouter.exactInputSingle`. The RouterContract transfers `tokenIn`
///         to this adapter before calling `executeAdapter`; output is sent back to the caller.
/// @dev V3 quoting is non-view (QuoterV2 mutates state), so `getQuote` returns the caller-supplied
///      expected amount for off-chain sizing; on-chain slippage is enforced by RouterContract and
///      by `amountOutMinimum` here.
contract UniswapAdapter is IProtocolAdapter {
    using SafeERC20 for IERC20;

    ISwapRouterV3 public immutable swapRouter;

    struct SwapArgs {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint256 expectedOut; // off-chain quote, echoed by getQuote
    }

    constructor(address swapRouter_) {
        if (swapRouter_ == address(0)) revert SafeExecution.ZeroAddress();
        swapRouter = ISwapRouterV3(swapRouter_);
    }

    function getQuote(bytes calldata params) external pure returns (uint256 estimatedOut) {
        SwapArgs memory a = abi.decode(params, (SwapArgs));
        return a.expectedOut;
    }

    function buildTx(bytes calldata params) external view returns (address target, bytes memory callData) {
        SwapArgs memory a = abi.decode(params, (SwapArgs));
        ISwapRouterV3.ExactInputSingleParams memory p = ISwapRouterV3.ExactInputSingleParams({
            tokenIn: a.tokenIn,
            tokenOut: a.tokenOut,
            fee: a.fee,
            recipient: msg.sender,
            deadline: block.timestamp,
            amountIn: a.amountIn,
            amountOutMinimum: a.amountOutMinimum,
            sqrtPriceLimitX96: 0
        });
        return (address(swapRouter), abi.encodeCall(ISwapRouterV3.exactInputSingle, (p)));
    }

    function executeAdapter(bytes calldata params) external returns (uint256 amountOut) {
        SwapArgs memory a = abi.decode(params, (SwapArgs));
        if (a.amountIn == 0) revert SafeExecution.ZeroAmount();

        IERC20(a.tokenIn).forceApprove(address(swapRouter), a.amountIn);

        amountOut = swapRouter.exactInputSingle(
            ISwapRouterV3.ExactInputSingleParams({
                tokenIn: a.tokenIn,
                tokenOut: a.tokenOut,
                fee: a.fee,
                recipient: msg.sender, // return output to the calling RouterContract
                deadline: block.timestamp,
                amountIn: a.amountIn,
                amountOutMinimum: a.amountOutMinimum,
                sqrtPriceLimitX96: 0
            })
        );
    }

    function getPositions(address) external pure returns (bytes memory) {
        return ""; // swaps are stateless — no standing position
    }

    function getRiskScore() external pure returns (uint256) {
        return 10; // low: audited, deep-liquidity DEX
    }
}
