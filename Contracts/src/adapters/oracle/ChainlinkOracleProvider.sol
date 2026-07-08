// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IOracleProvider} from "../../interfaces/IOracleProvider.sol";
import {AggregatorV3Interface} from "../../interfaces/IChainlink.sol";
import {SafeExecution} from "../../libraries/SafeExecution.sol";

interface IOracleAdapterReceive {
    function receiveResult(bytes32 marketId, bytes calldata result) external;
}

/// @title ChainlinkOracleProvider
/// @notice Real IOracleProvider for PRICE-threshold prediction markets (e.g. "BTC >= $50k at expiry").
///         Chainlink is authoritative and has no dispute window, so resolution is a single fresh feed
///         read pushed to the OracleAdapter. Cannot resolve arbitrary events — use UMAOracleProvider
///         for those.
/// @dev `resolve` is a separate call (not done inside `requestResolution`) because the adapter's
///      `requestResolution` and `receiveResult` are both nonReentrant; pushing the result in the same
///      call would re-enter and revert.
contract ChainlinkOracleProvider is IOracleProvider {
    struct Query {
        address feed; // Chainlink aggregator
        int256 threshold; // in the feed's native decimals
        uint8 outcomeIfAtOrAbove; // winning outcome when answer >= threshold
        uint8 outcomeIfBelow; // winning outcome when answer < threshold
        bool armed;
    }

    address public immutable adapter;
    uint256 public constant maxStaleness = 3600; // no setter — fixed heartbeat tolerance

    mapping(bytes32 => Query) public queryOf;

    error NotArmed(bytes32 marketId);
    error StalePrice(bytes32 marketId, uint256 updatedAt);
    error InvalidPrice(bytes32 marketId, int256 answer);

    event Armed(bytes32 indexed marketId, address feed, int256 threshold);
    event Resolved(bytes32 indexed marketId, uint8 outcome, int256 answer);

    constructor(address adapter_) {
        if (adapter_ == address(0)) revert SafeExecution.ZeroAddress();
        adapter = adapter_;
    }

    function isOracleProvider() external pure returns (bool) {
        return true;
    }

    /// @inheritdoc IOracleProvider
    /// @dev `oracleQuery` = abi.encode(address feed, int256 threshold, uint8 atOrAbove, uint8 below).
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external {
        if (msg.sender != adapter) revert SafeExecution.Unauthorized(msg.sender);
        (address feed, int256 threshold, uint8 atOrAbove, uint8 below) =
            abi.decode(oracleQuery, (address, int256, uint8, uint8));
        if (feed == address(0)) revert SafeExecution.ZeroAddress();
        queryOf[marketId] = Query(feed, threshold, atOrAbove, below, true);
        emit Armed(marketId, feed, threshold);
    }

    /// @notice Read the feed and push the resolved outcome. Permissionless — the price is authoritative.
    function resolve(bytes32 marketId) external {
        Query memory q = queryOf[marketId];
        if (!q.armed) revert NotArmed(marketId);

        (, int256 answer,, uint256 updatedAt,) = AggregatorV3Interface(q.feed).latestRoundData();
        if (answer <= 0) revert InvalidPrice(marketId, answer);
        if (block.timestamp - updatedAt > maxStaleness) revert StalePrice(marketId, updatedAt);

        uint8 outcome = answer >= q.threshold ? q.outcomeIfAtOrAbove : q.outcomeIfBelow;
        delete queryOf[marketId]; // one-shot
        IOracleAdapterReceive(adapter).receiveResult(marketId, abi.encode(outcome));
        emit Resolved(marketId, outcome, answer);
    }

    /// @inheritdoc IOracleProvider
    /// @dev Chainlink is authoritative: no dispute window.
    function isDisputeWindowOpen(bytes32) external pure returns (bool) {
        return false;
    }
}
