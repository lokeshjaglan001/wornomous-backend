// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {UserOperation} from "@account-abstraction/contracts/interfaces/UserOperation.sol";

interface IAccountValidate {
    function validateUserOp(UserOperation calldata userOp, bytes32 userOpHash, uint256 missingAccountFunds)
        external
        returns (uint256 validationData);
}

/// @notice Minimal ERC-4337 EntryPoint for tests. Implements just enough to drive the validate →
///         execute flow: `getUserOpHash` (what the account's signature is over) and `handleOps`
///         (validate the op, then invoke the account's `callData`). Not a full EntryPoint — no
///         staking, prefund accounting, or aggregation.
contract MockEntryPoint {
    error InvalidValidationData(uint256 data);
    error CallFailed(bytes reason);

    event UserOpHandled(address indexed sender, bool success);

    function getUserOpHash(UserOperation calldata userOp) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                userOp.sender,
                userOp.nonce,
                keccak256(userOp.initCode),
                keccak256(userOp.callData),
                userOp.callGasLimit,
                userOp.verificationGasLimit,
                userOp.preVerificationGas,
                userOp.maxFeePerGas,
                userOp.maxPriorityFeePerGas,
                keccak256(userOp.paymasterAndData),
                address(this),
                block.chainid
            )
        );
    }

    function handleOps(UserOperation[] calldata ops) external {
        for (uint256 i; i < ops.length; ++i) {
            UserOperation calldata op = ops[i];
            bytes32 hash = getUserOpHash(op);
            uint256 validationData = IAccountValidate(op.sender).validateUserOp(op, hash, 0);
            // sigAuthorizer (low 160 bits) must be 0 (valid). Time-range bits are ignored by this mock.
            // forge-lint: disable-next-line(unsafe-typecast)
            if (uint160(validationData) != 0) revert InvalidValidationData(validationData);

            (bool ok, bytes memory ret) = op.sender.call(op.callData);
            if (!ok) revert CallFailed(ret);
            emit UserOpHandled(op.sender, ok);
        }
    }
}
