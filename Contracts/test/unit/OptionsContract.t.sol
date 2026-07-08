// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {WORNOMOUSStack} from "../util/WORNOMOUSDeployer.sol";
import {OptionsContract} from "../../src/derivatives/OptionsContract.sol";
import {SettlementContract} from "../../src/core/SettlementContract.sol";
import {MockPriceFeed} from "../mocks/MockStage3.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

contract OptionsContractTest is Test {
    WORNOMOUSStack stack;
    OptionsContract options;
    SettlementContract settlement;
    MockPriceFeed feed;
    MockERC20 underlying;

    address writer = makeAddr("writer");

    function setUp() public {
        stack = new WORNOMOUSStack();
        stack.deployStage1(address(this), 1_000e18, 2);
        settlement = stack.settlement();
        options = OptionsContract(
            address(new ERC1967Proxy(address(new OptionsContract()), abi.encodeCall(OptionsContract.initialize, (address(stack.acl()), address(stack.registry()), address(stack.feeCollector()), address(settlement)))))
        );
        options.setEscrow(address(stack.escrow()));
        feed = new MockPriceFeed();
        underlying = new MockERC20("Under", "UND", 18);

        stack.registry().registerAdapter(options.PRICE_FEED(), address(feed), 1);
        // Options needs EXECUTOR (settlement.distribute) + AUTOMATION (escrow.release).
        stack.acl().grantRole(stack.acl().EXECUTOR_ROLE(), address(options));
        stack.acl().grantRole(stack.acl().AUTOMATION_ROLE(), address(options));
    }

    function _write(uint256 strike, uint256 expiry, uint8 optionType, uint256 collateral) internal returns (bytes32) {
        underlying.mint(writer, collateral);
        vm.startPrank(writer);
        underlying.approve(address(options), collateral);
        bytes32 id = options.writeOption(OptionsContract.OptionParams({
            underlying: address(underlying),
            strike: strike,
            expiry: expiry,
            optionType: optionType,
            collateralAmount: collateral
        }));
        vm.stopPrank();
        return id;
    }

    function test_Write_RevertsPastExpiry() public {
        underlying.mint(writer, 100e18);
        vm.startPrank(writer);
        underlying.approve(address(options), 100e18);
        vm.expectRevert();
        options.writeOption(OptionsContract.OptionParams(address(underlying), 1e18, block.timestamp, 0, 100e18));
        vm.stopPrank();
    }

    function test_Exercise_ITM_Pays() public {
        bytes32 id = _write(100e18, block.timestamp + 1 days, 0, 100e18); // call, strike 100
        feed.setPrice(address(underlying), 150e18); // price 150 > strike -> ITM, intrinsic 50
        vm.prank(writer);
        options.exercise(id);
        assertEq(settlement.getClaimable(writer, id), 50e18);
    }

    function test_Exercise_OTM_Reverts() public {
        bytes32 id = _write(100e18, block.timestamp + 1 days, 0, 100e18);
        feed.setPrice(address(underlying), 80e18); // 80 < strike -> OTM for a call
        vm.prank(writer);
        vm.expectRevert();
        options.exercise(id);
    }

    function test_Exercise_AfterExpiryReverts() public {
        bytes32 id = _write(100e18, block.timestamp + 1 days, 0, 100e18);
        feed.setPrice(address(underlying), 150e18);
        vm.warp(block.timestamp + 2 days);
        vm.prank(writer);
        vm.expectRevert();
        options.exercise(id);
    }

    function test_Expire_ReturnsCollateral() public {
        bytes32 id = _write(100e18, block.timestamp + 1 days, 0, 100e18);
        vm.warp(block.timestamp + 2 days);
        options.expire(id);
        assertEq(underlying.balanceOf(writer), 100e18); // full collateral back
    }

    function test_Expire_BeforeExpiryReverts() public {
        bytes32 id = _write(100e18, block.timestamp + 1 days, 0, 100e18);
        vm.expectRevert();
        options.expire(id);
    }

    /// @notice #10: with a 6-decimal underlying (e.g. USDC), the 18-dec intrinsic must be rescaled to
    ///         token decimals before capping. Old code compared 50e18 intrinsic vs 100e6 collateral and
    ///         paid the FULL 100e6; correct payout is 50e6.
    function test_Exercise_ITM_6DecimalUnderlying() public {
        MockERC20 usdc = new MockERC20("USDC", "USDC", 6);
        usdc.mint(writer, 100e6);
        vm.startPrank(writer);
        usdc.approve(address(options), 100e6);
        bytes32 id = options.writeOption(
            OptionsContract.OptionParams(address(usdc), 100e18, block.timestamp + 1 days, 0, 100e6)
        );
        vm.stopPrank();

        feed.setPrice(address(usdc), 150e18); // strike 100, price 150 -> intrinsic 50 (18-dec)
        vm.prank(writer);
        options.exercise(id);
        assertEq(settlement.getClaimable(writer, id), 50e6); // 50, in USDC's 6 decimals
    }

    function testFuzz_Exercise_PayoutNeverExceedsLockedCollateral(uint256 strike, uint256 currentPrice, uint256 collateral) public {
        strike = bound(strike, 1, 1e24);
        currentPrice = bound(currentPrice, 1, 1e24);
        collateral = bound(collateral, 1e18, 1e24);

        bytes32 id = _write(strike, block.timestamp + 1 days, 0, collateral); // call
        feed.setPrice(address(underlying), currentPrice);

        vm.prank(writer);
        try options.exercise(id) {
            uint256 payout = settlement.getClaimable(writer, id);
            assertLe(payout, collateral); // payout can NEVER exceed locked collateral
        } catch {
            // OTM or other revert acceptable
        }
    }
}
