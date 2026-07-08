// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {IAaveV3Pool} from "../interfaces/IExternalProtocols.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title AaveAdapter
/// @notice Wraps Aave V3 Pool for supply/withdraw (lending) and borrow/repay, selected by an
///         action-type field in the encoded params.
contract AaveAdapter is IProtocolAdapter {
    using SafeERC20 for IERC20;

    enum Action {
        Supply,
        Withdraw,
        Borrow,
        Repay
    }

    IAaveV3Pool public immutable pool;
    uint256 internal constant VARIABLE_RATE = 2; // Aave V3 variable interest mode

    struct AaveArgs {
        Action action;
        address asset;
        uint256 amount;
        address onBehalfOf;
    }

    constructor(address pool_) {
        if (pool_ == address(0)) revert SafeExecution.ZeroAddress();
        pool = IAaveV3Pool(pool_);
    }

    function getQuote(bytes calldata params) external pure returns (uint256 estimatedOut) {
        AaveArgs memory a = abi.decode(params, (AaveArgs));
        return a.amount; // lending is 1:1 in principal terms
    }

    function buildTx(bytes calldata) external view returns (address target, bytes memory callData) {
        return (address(pool), "");
    }

    function executeAdapter(bytes calldata params) external returns (uint256 amountOut) {
        AaveArgs memory a = abi.decode(params, (AaveArgs));
        if (a.amount == 0) revert SafeExecution.ZeroAmount();
        address beneficiary = a.onBehalfOf == address(0) ? msg.sender : a.onBehalfOf;

        if (a.action == Action.Supply) {
            IERC20(a.asset).forceApprove(address(pool), a.amount);
            pool.supply(a.asset, a.amount, beneficiary, 0);
            return a.amount;
        } else if (a.action == Action.Withdraw) {
            return pool.withdraw(a.asset, a.amount, msg.sender);
        } else if (a.action == Action.Borrow) {
            pool.borrow(a.asset, a.amount, VARIABLE_RATE, 0, beneficiary);
            IERC20(a.asset).safeTransfer(msg.sender, a.amount);
            return a.amount;
        } else {
            // Repay
            IERC20(a.asset).forceApprove(address(pool), a.amount);
            return pool.repay(a.asset, a.amount, VARIABLE_RATE, beneficiary);
        }
    }

    function getPositions(address user) external pure returns (bytes memory) {
        // Coarse: aToken/debt balances are read off-chain; adapter echoes the queried user.
        return abi.encode(user);
    }

    function getRiskScore() external pure returns (uint256) {
        return 20; // low-medium: audited money market, oracle/liquidation dependent
    }
}
