// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ERC4626Upgradeable} from
    "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from
    "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {WORNOMOUSBase} from "./WORNOMOUSBase.sol";
import {IRegistry} from "../interfaces/IRegistry.sol";
import {IProtocolAdapter} from "../interfaces/IProtocolAdapter.sol";
import {SafeExecution} from "../libraries/SafeExecution.sol";

/// @title VaultContract
/// @notice ERC-4626 custody for pooled strategy/yield products. Share accounting is inherited
///         from OpenZeppelin's audited base; this contract only adds pause/reentrancy guards,
///         role-gated rebalancing, and a value-loss guard.
contract VaultContract is
    Initializable,
    WORNOMOUSBase,
    ERC4626Upgradeable,
    PausableUpgradeable,
    ReentrancyGuardUpgradeable
{
    using SafeERC20 for IERC20;

    IRegistry public registry;
    uint256 public rebalanceToleranceBps; // max acceptable totalAssets drop on a rebalance

    uint256 internal constant BPS = 10_000;

    event Rebalanced(address indexed executor, bytes32 protocolId, uint256 assetsBefore, uint256 assetsAfter);
    event RegistrySet(address registry);
    event RebalanceToleranceSet(uint256 bps);

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address accessControl_, IERC20 asset_, string memory name_, string memory symbol_)
        external
        initializer
    {
        __WORNOMOUSBase_init(accessControl_);
        __ERC20_init(name_, symbol_);
        __ERC4626_init(IERC20(address(asset_)));
        __Pausable_init();
        __ReentrancyGuard_init();
        rebalanceToleranceBps = 100; // 1% default
    }

    // ---------------------------------------------------------------------
    // ERC4626 overrides — add pause + reentrancy guards only, keep base accounting.
    // ---------------------------------------------------------------------
    function deposit(uint256 assets, address receiver)
        public
        override
        whenNotPaused
        nonReentrant
        returns (uint256)
    {
        return super.deposit(assets, receiver);
    }

    function mint(uint256 shares, address receiver)
        public
        override
        whenNotPaused
        nonReentrant
        returns (uint256)
    {
        return super.mint(shares, receiver);
    }

    function withdraw(uint256 assets, address receiver, address owner)
        public
        override
        whenNotPaused
        nonReentrant
        returns (uint256)
    {
        return super.withdraw(assets, receiver, owner);
    }

    function redeem(uint256 shares, address receiver, address owner)
        public
        override
        whenNotPaused
        nonReentrant
        returns (uint256)
    {
        return super.redeem(shares, receiver, owner);
    }

    // ---------------------------------------------------------------------
    // Rebalance (EXECUTOR_ROLE, value-loss guarded)
    // ---------------------------------------------------------------------
    /// @param strategyData abi.encode(bytes32 protocolId, uint256 amount, bytes adapterCalldata)
    /// @dev Slither flags `reentrancy-balance` here because `totalAssets()` (an asset-balance read)
    ///      is used before and after the external adapter call. This is an ACCEPTED / mitigated
    ///      finding: (1) the function is `nonReentrant`, so no re-entry is possible, and (2) the
    ///      before/after balance comparison is precisely the value-loss guard — its whole purpose is
    ///      to detect a misbehaving adapter. No funds decision is made on a stale balance.
    function rebalance(bytes calldata strategyData)
        external
        nonReentrant
        onlyACRole(accessControl.EXECUTOR_ROLE())
    {
        if (address(registry) == address(0)) revert SafeExecution.ZeroAddress();
        (bytes32 protocolId, uint256 amount, bytes memory adapterCalldata) =
            abi.decode(strategyData, (bytes32, uint256, bytes));

        address adapter = registry.getAdapter(protocolId);

        uint256 assetsBefore = totalAssets();

        // Forward idle assets to the strategy adapter, then execute.
        if (amount > 0) {
            IERC20(asset()).safeTransfer(adapter, amount);
        }
        // Reviewed false positives: the fn is `nonReentrant` (no re-entry possible) and the adapter's
        // return is intentionally ignored — realised value is measured via the totalAssets() delta.
        // slither-disable-next-line reentrancy-balance,unused-return
        IProtocolAdapter(adapter).executeAdapter(adapterCalldata);

        uint256 assetsAfter = totalAssets();

        // Guard: a bad strategy must not silently destroy value beyond tolerance.
        uint256 minAcceptable = assetsBefore - (assetsBefore * rebalanceToleranceBps) / BPS;
        if (assetsAfter < minAcceptable) {
            revert SafeExecution.SlippageExceeded(minAcceptable, assetsAfter);
        }
        emit Rebalanced(msg.sender, protocolId, assetsBefore, assetsAfter);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------
    function setRegistry(address registry_) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (registry_ == address(0)) revert SafeExecution.ZeroAddress();
        registry = IRegistry(registry_);
        emit RegistrySet(registry_);
    }

    function setRebalanceTolerance(uint256 bps) external onlyACRole(accessControl.ADMIN_ROLE()) {
        if (bps > BPS) revert SafeExecution.SlippageExceeded(BPS, bps);
        rebalanceToleranceBps = bps;
        emit RebalanceToleranceSet(bps);
    }

    function pause() external onlyACRole(accessControl.ADMIN_ROLE()) {
        _pause();
    }

    function unpause() external onlyACRole(accessControl.ADMIN_ROLE()) {
        _unpause();
    }

    uint256[46] private __gap;
}
