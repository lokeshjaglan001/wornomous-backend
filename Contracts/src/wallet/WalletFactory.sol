// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {SmartAccountContract} from "./SmartAccountContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title WalletFactory
/// @notice Deterministic (CREATE2) factory for WORNOMOUS ERC-4337 smart accounts. Idempotent: a
///         repeated create for the same owner/salt returns the existing account (bundlers rely on
///         this). The account address can be precomputed off-chain via `getAddress`.
contract WalletFactory {
    IEntryPoint public immutable entryPoint;
    address public immutable accessControl;

    event AccountCreated(address indexed owner, address indexed account, bytes32 salt);

    constructor(IEntryPoint entryPoint_, address accessControl_) {
        if (accessControl_ == address(0)) revert SafeExecution.ZeroAddress();
        entryPoint = entryPoint_;
        accessControl = accessControl_;
    }

    function createAccount(address owner, bytes32 salt) external returns (address account) {
        account = getAddress(owner, salt);
        if (account.code.length > 0) {
            return account; // already deployed — idempotent
        }
        account = address(new SmartAccountContract{salt: salt}(owner, entryPoint, accessControl));
        emit AccountCreated(owner, account, salt);
    }

    function getAddress(address owner, bytes32 salt) public view returns (address) {
        bytes memory bytecode = abi.encodePacked(
            type(SmartAccountContract).creationCode, abi.encode(owner, entryPoint, accessControl)
        );
        return Create2.computeAddress(salt, keccak256(bytecode));
    }
}
