// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISwapRouterV3, IAaveV3Pool, ITokenMessenger} from "../../src/interfaces/IExternalProtocols.sol";

interface IMintableBurnable {
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
}

/// @notice Minimal Uniswap V3 SwapRouter stand-in: burns tokenIn, mints tokenOut at `rate` (1e18).
contract MockSwapRouter is ISwapRouterV3 {
    using SafeERC20 for IERC20;

    uint256 public rate = 1e18;

    function setRate(uint256 r) external {
        rate = r;
    }

    function exactInputSingle(ExactInputSingleParams calldata p) external payable returns (uint256 amountOut) {
        IERC20(p.tokenIn).safeTransferFrom(msg.sender, address(this), p.amountIn);
        amountOut = (p.amountIn * rate) / 1e18;
        require(amountOut >= p.amountOutMinimum, "MockSwapRouter: slippage");
        IMintableBurnable(p.tokenOut).mint(p.recipient, amountOut);
    }
}

/// @notice Minimal Aave V3 Pool stand-in tracking supplied balances.
contract MockAavePool is IAaveV3Pool {
    using SafeERC20 for IERC20;

    mapping(address => mapping(address => uint256)) public supplied; // asset => user => amount

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        supplied[asset][onBehalfOf] += amount;
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        IERC20(asset).safeTransfer(to, amount);
        return amount;
    }

    function borrow(address asset, uint256 amount, uint256, uint16, address) external {
        IMintableBurnable(asset).mint(msg.sender, amount);
    }

    function repay(address asset, uint256 amount, uint256, address) external returns (uint256) {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        return amount;
    }

    function getReserveData(address) external pure returns (uint256) {
        return 0;
    }
}

/// @notice Minimal Lido stand-in: `submit` mints 1:1 stETH shares held by this contract.
contract MockLido {
    mapping(address => uint256) public balanceOf;
    uint256 public totalStaked;

    function submit(address) external payable returns (uint256) {
        balanceOf[msg.sender] += msg.value;
        totalStaked += msg.value;
        return msg.value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// @notice Minimal Circle CCTP TokenMessenger stand-in: burns USDC and emits a nonce.
contract MockTokenMessenger is ITokenMessenger {
    uint64 public nonce;
    uint256 public lastBurned;

    function depositForBurn(uint256 amount, uint32, bytes32, address burnToken)
        external
        returns (uint64)
    {
        IMintableBurnable(burnToken).burn(msg.sender, amount);
        lastBurned = amount;
        return ++nonce;
    }
}
