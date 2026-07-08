// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title Registry
/// @notice On-chain lookup of approved protocol adapters. Deployed behind a UUPS proxy for
///         consistency with the rest of Stage 1.
contract Registry is Initializable, WORNOMOUSBase {
    struct AdapterInfo {
        address adapter;
        uint8 version;
        bool active;
    }

    mapping(bytes32 => AdapterInfo) public adapters; // protocolId => info
    mapping(address => bool) public approvedAdapter; // O(1) reverse lookup
    bytes32[] private _protocolIds; // enumeration of every protocolId ever registered

    event AdapterRegistered(bytes32 indexed protocolId, address indexed adapter, uint8 version);
    event AdapterDeprecated(bytes32 indexed protocolId);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
    }

    modifier onlyAuthorized(bytes4 selector) {
        if (!accessControl.isAuthorized(msg.sender, selector)) {
            revert SafeExecution.Unauthorized(msg.sender);
        }
        _;
    }

    function registerAdapter(bytes32 protocolId, address adapter, uint8 version)
        external
        onlyAuthorized(this.registerAdapter.selector)
    {
        if (adapter == address(0)) revert SafeExecution.ZeroAddress();

        AdapterInfo storage info = adapters[protocolId];
        // Track a newly-seen protocolId for enumeration.
        if (info.adapter == address(0)) {
            _protocolIds.push(protocolId);
        } else if (info.adapter != adapter) {
            // Overwriting with a new adapter address: drop stale reverse-lookup entry.
            approvedAdapter[info.adapter] = false;
        }

        info.adapter = adapter;
        info.version = version;
        info.active = true;
        approvedAdapter[adapter] = true;

        emit AdapterRegistered(protocolId, adapter, version);
    }

    function deprecateAdapter(bytes32 protocolId)
        external
        onlyAuthorized(this.deprecateAdapter.selector)
    {
        AdapterInfo storage info = adapters[protocolId];
        if (info.adapter == address(0)) revert SafeExecution.ZeroAddress();
        info.active = false; // keep entry for historical event lookups
        approvedAdapter[info.adapter] = false;
        emit AdapterDeprecated(protocolId);
    }

    function getAdapter(bytes32 protocolId) external view returns (address) {
        AdapterInfo storage info = adapters[protocolId];
        if (!info.active) revert SafeExecution.ZeroAddress();
        return info.adapter;
    }

    function isApprovedAdapter(address adapter) external view returns (bool) {
        return approvedAdapter[adapter];
    }

    function listActiveAdapters() external view returns (bytes32[] memory) {
        uint256 total = _protocolIds.length;
        uint256 count = 0;
        for (uint256 i; i < total; ++i) {
            if (adapters[_protocolIds[i]].active) ++count;
        }
        bytes32[] memory out = new bytes32[](count);
        uint256 j = 0;
        for (uint256 i; i < total; ++i) {
            bytes32 id = _protocolIds[i];
            if (adapters[id].active) {
                out[j++] = id;
            }
        }
        return out;
    }

    uint256[47] private __gap;
}
