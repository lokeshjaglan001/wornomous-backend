// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IOracleProvider} from "../../src/interfaces/IOracleProvider.sol";

interface IOracleAdapterReceive {
    function receiveResult(bytes32 marketId, bytes calldata result) external;
}

/// @notice Test IOracleProvider. `requestResolution` just records; `pushResult` (test-only) drives
///         the callback into OracleAdapterContract with a chosen winning outcome.
contract MockOracleProvider is IOracleProvider {
    address public adapter;
    bool public disputeOpen;
    mapping(bytes32 => bool) public requested;

    constructor(address adapter_) {
        adapter = adapter_;
    }

    function isOracleProvider() external pure returns (bool) {
        return true;
    }

    function requestResolution(bytes32 marketId, bytes calldata) external {
        requested[marketId] = true;
    }

    function isDisputeWindowOpen(bytes32) external view returns (bool) {
        return disputeOpen;
    }

    function setDisputeOpen(bool v) external {
        disputeOpen = v;
    }

    /// @notice Test-only: simulate the provider delivering a result back to the adapter.
    function pushResult(bytes32 marketId, uint8 winningOutcome) external {
        IOracleAdapterReceive(adapter).receiveResult(marketId, abi.encode(winningOutcome));
    }
}
