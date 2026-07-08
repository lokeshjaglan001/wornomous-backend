// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title IAccessControlContract
/// @notice Minimal surface other WORNOMOUS contracts use to query the central
///         AccessControlContract for roles, pause state, and spending caps.
interface IAccessControlContract {
    function hasRole(bytes32 role, address account) external view returns (bool);

    function isAuthorized(address caller, bytes4 selector) external view returns (bool);

    function checkSpendingCap(address agent, uint256 amount) external returns (bool);

    function paused() external view returns (bool);

    /// @notice True once a timelock action with `actionId` has passed its delay and executed.
    ///         Used by every proxy's `_authorizeUpgrade` to gate upgrades behind the timelock.
    function isActionExecuted(bytes32 actionId) external view returns (bool);

    // Role identifiers (mirrors constants in AccessControlContract)
    function ADMIN_ROLE() external view returns (bytes32);
    function EXECUTOR_ROLE() external view returns (bytes32);
    function AI_AGENT_ROLE() external view returns (bytes32);
    function AUTOMATION_ROLE() external view returns (bytes32);
    function DISPUTE_ROLE() external view returns (bytes32);
}
