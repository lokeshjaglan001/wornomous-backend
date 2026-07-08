// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {ICredentialVerifier} from "../interfaces/ICredentialVerifier.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title IdentityContract
/// @notice On-chain identity/reputation with pluggable, verifier-agnostic credential attestations
///         (same pattern as Stage 2's IOracleProvider). Encodes NO KYC-specific business logic —
///         verification is delegated to registered `ICredentialVerifier` implementations.
contract IdentityContract is Initializable, WORNOMOUSBase {
    mapping(bytes32 => address) public verifiers; // credentialType => verifier
    mapping(address => mapping(bytes32 => bool)) public credentials;
    mapping(address => mapping(bytes32 => uint256)) public attestedAt;
    mapping(address => uint256) public activeCredentialCount;
    mapping(address => uint256) public firstAttestedAt;

    event VerifierRegistered(bytes32 indexed credentialType, address indexed verifier);
    event CredentialAttested(address indexed user, bytes32 indexed credentialType);
    event CredentialRevoked(address indexed user, bytes32 indexed credentialType);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_) external initializer {
        __WORNOMOUSBase_init(accessControl_);
    }

    function registerVerifier(bytes32 credentialType, address verifier)
        external
        onlyACRole(accessControl.ADMIN_ROLE())
    {
        if (verifier == address(0)) revert SafeExecution.ZeroAddress();
        if (verifier.code.length == 0 || !ICredentialVerifier(verifier).isCredentialVerifier()) {
            revert SafeExecution.ZeroAddress();
        }
        verifiers[credentialType] = verifier;
        emit VerifierRegistered(credentialType, verifier);
    }

    function attestCredential(address user, bytes32 credentialType, bytes calldata proof) external {
        if (msg.sender != verifiers[credentialType]) revert SafeExecution.Unauthorized(msg.sender);
        if (!ICredentialVerifier(msg.sender).verify(user, proof)) revert SafeExecution.Unauthorized(user);

        if (!credentials[user][credentialType]) {
            credentials[user][credentialType] = true;
            attestedAt[user][credentialType] = block.timestamp;
            activeCredentialCount[user] += 1;
            // slither-disable-next-line incorrect-equality
            if (firstAttestedAt[user] == 0) firstAttestedAt[user] = block.timestamp;
        }
        emit CredentialAttested(user, credentialType);
    }

    function revokeCredential(address user, bytes32 credentialType) external {
        bool isVerifier = msg.sender == verifiers[credentialType];
        bool isAdmin = accessControl.hasRole(accessControl.ADMIN_ROLE(), msg.sender);
        if (!isVerifier && !isAdmin) revert SafeExecution.Unauthorized(msg.sender);
        if (credentials[user][credentialType]) {
            credentials[user][credentialType] = false;
            activeCredentialCount[user] -= 1;
        }
        emit CredentialRevoked(user, credentialType);
    }

    /// @notice Reputation score. Formula (auditable, intentionally simple; richer off-chain-computed
    ///         scores can be pushed on-chain later):
    ///           score = 100 * activeCredentialCount + 10 * min(monthsSinceFirstCredential, 24)
    ///         i.e. each active credential is worth 100 points; account age adds up to 240 points,
    ///         capped at 2 years (24 months, 30-day months).
    function getReputationScore(address user) external view returns (uint256) {
        uint256 count = activeCredentialCount[user];
        uint256 first = firstAttestedAt[user];
        uint256 ageBonus = 0;
        if (first != 0) {
            // Whole-month integer division is intentional (age in complete 30-day months).
            // slither-disable-next-line divide-before-multiply
            uint256 months = (block.timestamp - first) / 30 days;
            if (months > 24) months = 24;
            ageBonus = months * 10;
        }
        return count * 100 + ageBonus;
    }

    function hasCredential(address user, bytes32 credentialType) external view returns (bool) {
        return credentials[user][credentialType];
    }

    uint256[44] private __gap;
}
