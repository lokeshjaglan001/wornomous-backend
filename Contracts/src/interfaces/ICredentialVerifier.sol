// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ICredentialVerifier
/// @notice Pluggable verifier for IdentityContract (KYC, DAO reputation, proof-of-personhood, …).
///         Same pattern as Stage 2's IOracleProvider: IdentityContract stays verifier-agnostic.
interface ICredentialVerifier {
    /// @notice Marker used by IdentityContract to validate a verifier on registration.
    function isCredentialVerifier() external pure returns (bool);

    /// @notice Verify `proof` attests `credentialType` for `user`.
    function verify(address user, bytes calldata proof) external view returns (bool);
}
