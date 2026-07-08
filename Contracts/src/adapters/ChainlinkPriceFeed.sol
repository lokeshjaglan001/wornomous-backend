// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IOptionsSettlement} from "../interfaces/IOptionsSettlement.sol";
import {AggregatorV3Interface} from "../interfaces/IChainlink.sol";
import {IAccessControlContract} from "../interfaces/IAccessControlContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title ChainlinkPriceFeed
/// @notice Real IOptionsSettlement price source backed by Chainlink AggregatorV3 feeds. One feed per
///         underlying, set by ADMIN. Normalises every feed to 18-decimal fixed point (the interface
///         contract) and rejects stale/non-positive answers so an option's ITM check is only ever made
///         against a fresh, valid price. Replaces the test MockPriceFeed in production.
contract ChainlinkPriceFeed is IOptionsSettlement {
    IAccessControlContract public immutable accessControl;

    mapping(address => address) public feedOf; // underlying => Chainlink aggregator
    uint256 public maxStaleness = 3600; // seconds; reject answers older than this

    error StalePrice(address underlying, uint256 updatedAt);
    error InvalidPrice(address underlying, int256 answer);
    error NoFeed(address underlying);

    event FeedSet(address indexed underlying, address indexed feed);
    event MaxStalenessSet(uint256 seconds_);

    modifier onlyAdmin() {
        if (!accessControl.hasRole(accessControl.ADMIN_ROLE(), msg.sender)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    constructor(address accessControl_) {
        if (accessControl_ == address(0)) revert SafeExecution.ZeroAddress();
        accessControl = IAccessControlContract(accessControl_);
    }

    function setFeed(address underlying, address feed) external onlyAdmin {
        if (underlying == address(0) || feed == address(0)) revert SafeExecution.ZeroAddress();
        feedOf[underlying] = feed;
        emit FeedSet(underlying, feed);
    }

    function setMaxStaleness(uint256 seconds_) external onlyAdmin {
        if (seconds_ == 0) revert SafeExecution.ZeroAmount();
        maxStaleness = seconds_;
        emit MaxStalenessSet(seconds_);
    }

    /// @inheritdoc IOptionsSettlement
    function getPrice(address underlying) external view returns (uint256) {
        address feed = feedOf[underlying];
        if (feed == address(0)) revert NoFeed(underlying);

        (, int256 answer,, uint256 updatedAt,) = AggregatorV3Interface(feed).latestRoundData();
        if (answer <= 0) revert InvalidPrice(underlying, answer);
        if (block.timestamp - updatedAt > maxStaleness) revert StalePrice(underlying, updatedAt);

        uint8 dec = AggregatorV3Interface(feed).decimals();
        uint256 price = uint256(answer);
        // Normalise to 18-decimal fixed point.
        if (dec < 18) return price * (10 ** (18 - dec));
        if (dec > 18) return price / (10 ** (dec - 18));
        return price;
    }
}
