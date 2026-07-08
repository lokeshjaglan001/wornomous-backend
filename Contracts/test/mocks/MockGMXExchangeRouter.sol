// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IGMXExchangeRouter, CreateOrderParams} from "../../src/interfaces/IGMX.sol";

/// @notice Minimal GMX ExchangeRouter test-double: `multicall` returns a fresh order key as the last
///         result (as createOrder would). Sub-calls (sendWnt/sendTokens/createOrder) are no-ops — the
///         adapter's order-metadata + callback translation is what's under test, not GMX internals.
contract MockGMXExchangeRouter is IGMXExchangeRouter {
    address public immutable routerAddr;
    uint256 public nonce;

    constructor(address router_) {
        routerAddr = router_;
    }

    function router() external view returns (address) {
        return routerAddr;
    }

    function sendWnt(address, uint256) external payable {}
    function sendTokens(address, address, uint256) external payable {}

    function createOrder(CreateOrderParams calldata) external payable returns (bytes32) {
        return keccak256(abi.encode("order", ++nonce));
    }

    function multicall(bytes[] calldata data) external payable returns (bytes[] memory results) {
        results = new bytes[](data.length);
        results[data.length - 1] = abi.encode(keccak256(abi.encode("order", ++nonce)));
    }
}
