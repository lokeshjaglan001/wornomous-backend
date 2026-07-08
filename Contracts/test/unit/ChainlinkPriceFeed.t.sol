// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {ChainlinkPriceFeed} from "../../src/adapters/ChainlinkPriceFeed.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {MockAggregatorV3} from "../mocks/MockAggregatorV3.sol";

contract ChainlinkPriceFeedTest is Test {
    ChainlinkPriceFeed feed;
    address underlying = address(0xABCD);

    function setUp() public {
        AccessControlContract acl = AccessControlContract(
            address(
                new ERC1967Proxy(
                    address(new AccessControlContract()),
                    abi.encodeCall(AccessControlContract.initialize, (address(this)))
                )
            )
        );
        feed = new ChainlinkPriceFeed(address(acl));
    }

    function test_Normalises8DecimalFeedTo18() public {
        MockAggregatorV3 agg = new MockAggregatorV3(8, 2000e8); // $2000, 8-dec (typical Chainlink)
        feed.setFeed(underlying, address(agg));
        assertEq(feed.getPrice(underlying), 2000e18);
    }

    function test_Normalises18DecimalFeed() public {
        MockAggregatorV3 agg = new MockAggregatorV3(18, 2000e18);
        feed.setFeed(underlying, address(agg));
        assertEq(feed.getPrice(underlying), 2000e18);
    }

    function test_RevertsOnStale() public {
        MockAggregatorV3 agg = new MockAggregatorV3(8, 2000e8);
        feed.setFeed(underlying, address(agg));
        vm.warp(block.timestamp + 2 hours); // > default 1h staleness
        vm.expectRevert();
        feed.getPrice(underlying);
    }

    function test_RevertsOnNonPositive() public {
        MockAggregatorV3 agg = new MockAggregatorV3(8, 0);
        agg.set(0, block.timestamp);
        feed.setFeed(underlying, address(agg));
        vm.expectRevert();
        feed.getPrice(underlying);
    }

    function test_RevertsNoFeed() public {
        vm.expectRevert();
        feed.getPrice(underlying);
    }
}
