// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IOptimisticOracleV3} from "../../src/interfaces/IUMA.sol";

/// @notice Conformant UMA OOv3 test-double. Pulls the bond on assert (as real OOv3 does), lets a test
///         preset the settlement truth per assertionId, and returns it on settle.
contract MockOptimisticOracleV3 is IOptimisticOracleV3 {
    using SafeERC20 for IERC20;

    IERC20 public immutable currency;
    uint256 public bond;
    uint256 private _nonce;
    mapping(bytes32 => bool) public truth; // assertionId => settles truthfully

    constructor(IERC20 currency_, uint256 bond_) {
        currency = currency_;
        bond = bond_;
    }

    function getMinimumBond(address) external view returns (uint256) {
        return bond;
    }

    function defaultIdentifier() external pure returns (bytes32) {
        return keccak256("ASSERT_TRUTH");
    }

    function defaultCurrency() external view returns (IERC20) {
        return currency;
    }

    function assertTruth(
        bytes calldata,
        address,
        address,
        address,
        uint64,
        IERC20 currency_,
        uint256 bond_,
        bytes32,
        bytes32
    ) external returns (bytes32 assertionId) {
        currency_.safeTransferFrom(msg.sender, address(this), bond_); // real OOv3 escrows the bond
        assertionId = keccak256(abi.encode(++_nonce, block.timestamp));
    }

    /// @notice Test hook: set whether an assertion settles truthfully.
    function setTruth(bytes32 assertionId, bool v) external {
        truth[assertionId] = v;
    }

    function settleAndGetAssertionResult(bytes32 assertionId) external view returns (bool) {
        return truth[assertionId];
    }
}
