// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {BaseAccount} from "@account-abstraction/contracts/core/BaseAccount.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {UserOperation} from "@account-abstraction/contracts/interfaces/UserOperation.sol";
import {_packValidationData} from "@account-abstraction/contracts/core/Helpers.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IAccessControlContract} from "../interfaces/IAccessControlContract.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title SmartAccountContract
/// @notice ERC-4337 smart account extending account-abstraction's audited `BaseAccount`. WORNOMOUS
///         additions: owner + session-key auth, per-session-key selector allowlists, and spending
///         caps enforced through Stage 1's `AccessControlContract`.
///
/// @dev Spend-amount extraction: session-key ops must call this account's `execute(target,value,data)`.
///      The gated downstream selector is `bytes4(data)`; the spend amount is `value` when non-zero,
///      otherwise the uint256 ABI word at the per-selector `SpendRule.word` index of `data` (word 0 =
///      `data[4:36]`). Every session-key-allowed selector MUST have a registered `SpendRule` — for
///      flat `fn(uint256 amount, ...)` word 0; for struct-wrapped calls (e.g. RouterContract.executeSwap,
///      PredictionMarket.buy) the word index of the amount field inside the ABI head. Selectors that
///      move no ERC20 value register `SPEND_NONE`. Extraction is FAIL-CLOSED: a session-key op whose
///      selector has no registered rule is rejected, so the spending cap can never be silently bypassed.
contract SmartAccountContract is BaseAccount {
    using ECDSA for bytes32;
    using MessageHashUtils for bytes32;

    /// @dev Sentinel word index meaning "this selector carries no ERC20 spend" (cap not applicable).
    uint256 public constant SPEND_NONE = type(uint256).max;

    struct SessionKey {
        uint48 validUntil;
        bool exists;
    }

    /// @dev How to read the spend amount out of a downstream call's ABI payload.
    struct SpendRule {
        bool set; // owner registered this selector
        bool spends; // false => SPEND_NONE (no ERC20 amount to cap)
        uint32 word; // 0-based uint256 word index in `data` after the 4-byte selector
    }

    address public immutable owner;
    IEntryPoint private immutable _entryPoint;
    IAccessControlContract public immutable accessControl;

    mapping(address => SessionKey) public sessionKeys;
    mapping(address => mapping(bytes4 => bool)) public allowedSelector;
    /// @dev Selector-global: the ABI amount layout is a property of the target function, matching the
    ///      existing selector-scoped (not target-scoped) allowlist model.
    mapping(bytes4 => SpendRule) public spendRule;

    error NotOwnerOrEntryPoint();
    error SelectorNotAllowed(address sessionKey, bytes4 selector);
    error SpendingCapExceeded(address sessionKey, uint256 amount);
    error SpendRuleMissing(bytes4 selector);
    error LengthMismatch();
    error SessionKeyExpired(address sessionKey);

    event SessionKeyRegistered(address indexed sessionKey, uint256 validUntil);
    event SessionKeyRevoked(address indexed sessionKey);
    event Executed(address indexed target, uint256 value);

    constructor(address owner_, IEntryPoint entryPoint_, address accessControl_) {
        if (owner_ == address(0) || accessControl_ == address(0)) revert SafeExecution.ZeroAddress();
        owner = owner_;
        _entryPoint = entryPoint_;
        accessControl = IAccessControlContract(accessControl_);
    }

    receive() external payable {}

    function entryPoint() public view override returns (IEntryPoint) {
        return _entryPoint;
    }

    // ---------------------------------------------------------------------
    // ERC-4337 validation (owner + session key + spending cap)
    // ---------------------------------------------------------------------
    /// @dev The ERC-4337 override point. `BaseAccount.validateUserOp` calls this after
    ///      `_requireFromEntryPoint`, then runs `_validateNonce` + `_payPrefund`. All WORNOMOUS-specific
    ///      auth (owner / session key / spending cap) lives here.
    function _validateSignature(UserOperation calldata userOp, bytes32 userOpHash)
        internal
        override
        returns (uint256)
    {
        bytes32 ethHash = userOpHash.toEthSignedMessageHash();
        // Third tuple element (errored bytes32) intentionally discarded.
        // slither-disable-next-line unused-return
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(ethHash, userOp.signature);
        if (err != ECDSA.RecoverError.NoError) return SIG_VALIDATION_FAILED;

        // Owner: full authority.
        if (recovered == owner) return 0;

        // Session key: must exist, be unexpired, allowed for the downstream selector, and within cap.
        SessionKey memory sk = sessionKeys[recovered];
        if (!sk.exists) return SIG_VALIDATION_FAILED;

        (bytes4 innerSelector, uint256 amount, bool amountResolved) = _extractCall(userOp.callData);
        if (!allowedSelector[recovered][innerSelector]) {
            revert SelectorNotAllowed(recovered, innerSelector);
        }
        // Fail-closed: an allowed selector with no registered spend rule has an unknown ABI, so its
        // spend cannot be bounded — reject rather than let it slip past the cap.
        if (!amountResolved) revert SpendRuleMissing(innerSelector);
        // Spending cap enforced via Stage 1 AccessControlContract (records the spend).
        if (amount > 0 && !accessControl.checkSpendingCap(recovered, amount)) {
            revert SpendingCapExceeded(recovered, amount);
        }
        // Pack the session key's expiry as the validation time-range (sig ok = false).
        return _packValidationData(false, sk.validUntil, 0);
    }

    /// @dev Decode `execute(target,value,data)` from `callData` and derive (downstream selector, spend,
    ///      resolved). `resolved` is false only when a session-key `execute` targets a selector with no
    ///      registered `SpendRule` — the caller treats that as fail-closed.
    function _extractCall(bytes calldata callData)
        internal
        view
        returns (bytes4 selector, uint256 amount, bool resolved)
    {
        if (callData.length < 4) return (bytes4(0), 0, true);
        // Only `execute(...)` calls are gateable by a session key.
        if (bytes4(callData[:4]) != this.execute.selector) return (bytes4(callData[:4]), 0, true);

        (, uint256 value, bytes memory data) = abi.decode(callData[4:], (address, uint256, bytes));
        // Deliberate: extract the leading 4-byte function selector from the downstream calldata.
        // forge-lint: disable-next-line(unsafe-typecast)
        selector = data.length >= 4 ? bytes4(data) : bytes4(0);

        // Native value spend is self-describing; the cap applies directly, no rule needed.
        if (value > 0) return (selector, value, true);

        SpendRule memory r = spendRule[selector];
        if (!r.set) return (selector, 0, false); // unknown ABI -> fail closed upstream
        if (!r.spends) return (selector, 0, true); // declared to carry no ERC20 spend

        // Read the uint256 amount at word `r.word`: byte offset 4 + 32*word into the payload.
        uint256 off = 4 + 32 * uint256(r.word);
        if (data.length >= off + 32) {
            bytes32 word;
            assembly {
                word := mload(add(data, add(0x20, off)))
            }
            amount = uint256(word);
        }
        resolved = true;
    }

    // ---------------------------------------------------------------------
    // Execution
    // ---------------------------------------------------------------------
    function execute(address target, uint256 value, bytes calldata data) external {
        if (msg.sender != address(entryPoint()) && msg.sender != owner) revert NotOwnerOrEntryPoint();
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        if (!ok) {
            // bubble the original revert reason
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        emit Executed(target, value);
    }

    // ---------------------------------------------------------------------
    // Session key management (owner only)
    // ---------------------------------------------------------------------
    /// @param spendWords Parallel to `allowedSelectors`: the uint256 word index (in the downstream
    ///        call's payload after its 4-byte selector) holding the spend amount, or `SPEND_NONE` for
    ///        selectors that move no ERC20 value. Required for every selector so the spending cap is
    ///        always enforceable (fail-closed).
    function registerSessionKey(
        address sessionKey,
        uint256 validUntil,
        bytes4[] calldata allowedSelectors,
        uint256[] calldata spendWords
    ) external {
        if (msg.sender != owner) revert NotOwnerOrEntryPoint();
        if (sessionKey == address(0)) revert SafeExecution.ZeroAddress();
        if (allowedSelectors.length != spendWords.length) revert LengthMismatch();
        sessionKeys[sessionKey] = SessionKey({validUntil: SafeCast.toUint48(validUntil), exists: true});
        for (uint256 i; i < allowedSelectors.length; ++i) {
            allowedSelector[sessionKey][allowedSelectors[i]] = true;
            uint256 w = spendWords[i];
            spendRule[allowedSelectors[i]] = w == SPEND_NONE
                ? SpendRule({set: true, spends: false, word: 0})
                : SpendRule({set: true, spends: true, word: SafeCast.toUint32(w)});
        }
        emit SessionKeyRegistered(sessionKey, validUntil);
    }

    function revokeSessionKey(address sessionKey) external {
        if (msg.sender != owner) revert NotOwnerOrEntryPoint();
        delete sessionKeys[sessionKey];
        emit SessionKeyRevoked(sessionKey);
    }

    function isSessionKeyAllowed(address sessionKey, bytes4 selector) external view returns (bool) {
        return sessionKeys[sessionKey].exists && allowedSelector[sessionKey][selector];
    }
}
