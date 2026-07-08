// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {UniswapAdapter} from "../../src/adapters/UniswapAdapter.sol";
import {AaveAdapter} from "../../src/adapters/AaveAdapter.sol";
import {LidoAdapter} from "../../src/adapters/LidoAdapter.sol";
import {BridgeAdapter} from "../../src/adapters/BridgeAdapter.sol";
import {ILido} from "../../src/interfaces/IExternalProtocols.sol";

/// @notice Mainnet-fork integration tests for the four Stage 1 adapters against real protocol
///         state. Requires MAINNET_RPC_URL; the whole suite is skipped when it is unset so CI
///         without an archive/full node stays green.
contract AdaptersForkTest is Test {
    // Mainnet addresses.
    address constant UNISWAP_V3_ROUTER = 0xE592427A0AEce92De3Edee1F18E0157C05861564;
    address constant AAVE_V3_POOL = 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2;
    address constant LIDO_STETH = 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84;
    address constant CCTP_TOKEN_MESSENGER = 0xBd3fa81B58Ba92a82136038B25aDec7066af3155;
    address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    address caller = makeAddr("router");
    bool forked;

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            forked = false;
            return;
        }
        vm.createSelectFork(rpc);
        forked = true;
    }

    modifier onlyForked() {
        if (!forked) {
            vm.skip(true);
            return;
        }
        _;
    }

    function test_Fork_UniswapAdapter_Swap() public onlyForked {
        UniswapAdapter adapter = new UniswapAdapter(UNISWAP_V3_ROUTER);
        uint256 amountIn = 1_000e6; // 1000 USDC
        deal(USDC, address(adapter), amountIn);

        UniswapAdapter.SwapArgs memory args = UniswapAdapter.SwapArgs({
            tokenIn: USDC,
            tokenOut: WETH,
            fee: 500,
            amountIn: amountIn,
            amountOutMinimum: 1, // fork price unknown; assert positive below
            expectedOut: 0
        });
        vm.prank(caller);
        uint256 out = adapter.executeAdapter(abi.encode(args));
        assertGt(out, 0, "received WETH");
        assertEq(IERC20(WETH).balanceOf(caller), out);
    }

    function test_Fork_AaveAdapter_Supply() public onlyForked {
        AaveAdapter adapter = new AaveAdapter(AAVE_V3_POOL);
        uint256 amount = 1_000e6;
        deal(USDC, address(adapter), amount);

        AaveAdapter.AaveArgs memory args = AaveAdapter.AaveArgs({
            action: AaveAdapter.Action.Supply,
            asset: USDC,
            amount: amount,
            onBehalfOf: caller
        });
        vm.prank(caller);
        uint256 supplied = adapter.executeAdapter(abi.encode(args));
        assertEq(supplied, amount);
    }

    function test_Fork_LidoAdapter_Stake() public onlyForked {
        LidoAdapter adapter = new LidoAdapter(LIDO_STETH);
        vm.deal(address(adapter), 1 ether);
        vm.prank(caller);
        uint256 shares = adapter.executeAdapter("");
        assertGt(shares, 0, "staked");
        // stETH balance ~ 1 ether (stETH submit+transfer double-rounding, a few wei).
        assertApproxEqAbs(ILido(LIDO_STETH).balanceOf(caller), 1 ether, 5);
    }

    function test_Fork_BridgeAdapter_Burn() public onlyForked {
        BridgeAdapter adapter = new BridgeAdapter(CCTP_TOKEN_MESSENGER, USDC);
        uint256 amount = 100e6;
        deal(USDC, address(adapter), amount);

        BridgeAdapter.BridgeArgs memory args = BridgeAdapter.BridgeArgs({
            amount: amount,
            destinationDomain: 6, // Base
            mintRecipient: bytes32(uint256(uint160(caller)))
        });
        vm.prank(caller);
        uint256 burned = adapter.executeAdapter(abi.encode(args));
        assertEq(burned, amount);
        assertEq(IERC20(USDC).balanceOf(address(adapter)), 0, "USDC burned");
    }
}
