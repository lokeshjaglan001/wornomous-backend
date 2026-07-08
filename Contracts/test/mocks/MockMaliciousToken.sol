// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface ISettlementClaim {
    function claim(bytes32 id) external returns (uint256);
}

/// @notice ERC20 whose `transfer` re-enters SettlementContract.claim (ERC777-style hook) to prove
///         the zero-before-transfer ordering blocks double-spend.
contract MockMaliciousToken is ERC20 {
    address public settlement;
    bytes32 public attackId;
    bool public armed;
    bool public reentryReverted; // observed: reentrant claim reverted (blocked)

    constructor() ERC20("Malicious", "EVIL") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setAttack(address settlement_, bytes32 id) external {
        settlement = settlement_;
        attackId = id;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        // Attempt reentry once, while tokens are mid-transfer out of the settlement contract.
        if (armed && from == settlement) {
            armed = false; // single-shot
            try ISettlementClaim(settlement).claim(attackId) {
                // reentrancy succeeded — would indicate a double-spend vulnerability
            } catch {
                reentryReverted = true;
            }
        }
        super._update(from, to, value);
    }
}
