// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IOracleProvider} from "../../interfaces/IOracleProvider.sol";
import {IOptimisticOracleV3} from "../../interfaces/IUMA.sol";
import {SafeExecution} from "../../libraries/SafeExecution.sol";

interface IOracleAdapterReceive {
    function receiveResult(bytes32 marketId, bytes calldata result) external;
}

/// @title UMAOracleProvider
/// @notice Real IOracleProvider backed by UMA's Optimistic Oracle V3. Trustless resolution of
///         arbitrary prediction-market outcomes: the market's claim template is armed by the
///         OracleAdapter, then anyone bonds an asserted winning outcome via `assertOutcome`. After the
///         UMA liveness (dispute) window passes undisputed — or the DVM resolves a dispute — `settle`
///         reads the truth and pushes the winning outcome back into the OracleAdapter.
/// @dev callbackRecipient is set to address(0): resolution is driven by an explicit `settle` call so it
///      never re-enters the adapter's nonReentrant `receiveResult` from inside UMA's own settle path.
contract UMAOracleProvider is IOracleProvider {
    using SafeERC20 for IERC20;

    IOptimisticOracleV3 public immutable oo;
    IERC20 public immutable bondToken;
    address public immutable adapter; // OracleAdapterContract
    uint64 public immutable liveness; // dispute window in seconds

    mapping(bytes32 => bytes) public claimOf; // marketId => claim template (armed by adapter)
    mapping(bytes32 => bytes32) public assertionOf; // marketId => UMA assertionId
    mapping(bytes32 => uint8) public assertedOutcome; // marketId => outcome the assertion claims wins
    mapping(bytes32 => uint64) public windowExpiry; // marketId => local liveness expiry
    mapping(bytes32 => bool) public armed;
    mapping(bytes32 => bool) public settled;

    error NotArmed(bytes32 marketId);
    error AlreadyAsserted(bytes32 marketId);
    error NotAsserted(bytes32 marketId);
    error AlreadySettled(bytes32 marketId);

    event Armed(bytes32 indexed marketId);
    event OutcomeAsserted(bytes32 indexed marketId, uint8 outcome, bytes32 assertionId, address asserter);
    event Settled(bytes32 indexed marketId, uint8 outcome, bool assertedTruthfully);

    constructor(address oo_, address bondToken_, address adapter_, uint64 liveness_) {
        if (oo_ == address(0) || bondToken_ == address(0) || adapter_ == address(0)) {
            revert SafeExecution.ZeroAddress();
        }
        if (liveness_ == 0) revert SafeExecution.ZeroAmount();
        oo = IOptimisticOracleV3(oo_);
        bondToken = IERC20(bondToken_);
        adapter = adapter_;
        liveness = liveness_;
    }

    function isOracleProvider() external pure returns (bool) {
        return true;
    }

    /// @inheritdoc IOracleProvider
    /// @dev Arms the market with its claim template. Only the OracleAdapter may call.
    function requestResolution(bytes32 marketId, bytes calldata oracleQuery) external {
        if (msg.sender != adapter) revert SafeExecution.Unauthorized(msg.sender);
        claimOf[marketId] = oracleQuery;
        armed[marketId] = true;
        emit Armed(marketId);
    }

    /// @notice Permissionlessly assert the winning outcome, posting the UMA bond (pulled from caller).
    ///         Anyone can dispute at UMA during the liveness window; a false assertion loses the bond.
    function assertOutcome(bytes32 marketId, uint8 outcome) external returns (bytes32 assertionId) {
        if (!armed[marketId]) revert NotArmed(marketId);
        if (assertionOf[marketId] != bytes32(0)) revert AlreadyAsserted(marketId);

        uint256 bond = oo.getMinimumBond(address(bondToken));
        bondToken.safeTransferFrom(msg.sender, address(this), bond);
        bondToken.forceApprove(address(oo), bond);

        bytes memory claim = abi.encodePacked(claimOf[marketId], " winningOutcome=", _u8(outcome));
        assertionId = oo.assertTruth(
            claim,
            msg.sender, // asserter (bond owner / recipient on success)
            address(0), // no callback — settlement is pulled via settle()
            address(0), // no escalation manager
            liveness,
            bondToken,
            bond,
            oo.defaultIdentifier(),
            bytes32(0)
        );

        assertionOf[marketId] = assertionId;
        assertedOutcome[marketId] = outcome;
        windowExpiry[marketId] = uint64(block.timestamp) + liveness;
        emit OutcomeAsserted(marketId, outcome, assertionId, msg.sender);
    }

    /// @notice After the liveness window (or DVM resolution), settle the assertion. On a truthful
    ///         assertion the winning outcome is pushed to the OracleAdapter; a false one clears the
    ///         assertion so a corrected outcome can be re-asserted.
    function settle(bytes32 marketId) external {
        bytes32 assertionId = assertionOf[marketId];
        if (assertionId == bytes32(0)) revert NotAsserted(marketId);
        if (settled[marketId]) revert AlreadySettled(marketId);

        bool assertedTruthfully = oo.settleAndGetAssertionResult(assertionId);
        uint8 outcome = assertedOutcome[marketId];

        if (assertedTruthfully) {
            settled[marketId] = true;
            IOracleAdapterReceive(adapter).receiveResult(marketId, abi.encode(outcome));
        } else {
            // Assertion rejected: allow a new assertion for this market.
            delete assertionOf[marketId];
            delete windowExpiry[marketId];
        }
        emit Settled(marketId, outcome, assertedTruthfully);
    }

    /// @inheritdoc IOracleProvider
    /// @dev Open until an assertion exists and its liveness window has passed. While open the PM must
    ///      not finalize — mirrors UMA's dispute period.
    function isDisputeWindowOpen(bytes32 marketId) external view returns (bool) {
        if (settled[marketId]) return false;
        if (assertionOf[marketId] == bytes32(0)) return true; // armed but not yet asserted
        return block.timestamp < windowExpiry[marketId];
    }

    /// @dev Minimal uint8 -> decimal ASCII for the human-readable claim string.
    function _u8(uint8 v) private pure returns (bytes memory) {
        if (v == 0) return "0";
        bytes memory b = new bytes(3);
        uint256 i = 3;
        uint8 n = v;
        while (n != 0) {
            i--;
            b[i] = bytes1(48 + (n % 10));
            n /= 10;
        }
        bytes memory out = new bytes(3 - i);
        for (uint256 j; j < out.length; j++) {
            out[j] = b[i + j];
        }
        return out;
    }
}
