// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {OracleAdapterContract} from "../../src/core/OracleAdapterContract.sol";
import {MockOracleProvider} from "../mocks/MockOracleProvider.sol";

/// @notice Spy PredictionMarket: records resolveMarket calls so the adapter callback can be asserted.
contract SpyPM {
    bool public resolved;
    bytes32 public lastMarket;
    uint8 public lastOutcome;

    function resolveMarket(bytes32 marketId, uint8 winningOutcome) external {
        resolved = true;
        lastMarket = marketId;
        lastOutcome = winningOutcome;
    }
}

contract OracleAdapterContractTest is Test {
    AccessControlContract acl;
    OracleAdapterContract oa;
    MockOracleProvider provider;
    SpyPM pm;

    address admin = makeAddr("admin");
    address stranger = makeAddr("stranger");
    bytes32 constant MKT = keccak256("MKT");

    function setUp() public {
        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        oa = OracleAdapterContract(
            address(new ERC1967Proxy(address(new OracleAdapterContract()), abi.encodeCall(OracleAdapterContract.initialize, (address(acl), address(0)))))
        );
        provider = new MockOracleProvider(address(oa));
        pm = new SpyPM();

        vm.startPrank(admin);
        oa.setPredictionMarket(address(pm));
        oa.setOracleSource(MKT, address(provider));
        vm.stopPrank();
    }

    function test_RequestResolution_OnlyPM() public {
        vm.prank(stranger);
        vm.expectRevert();
        oa.requestResolution(MKT, "");
    }

    function test_RequestResolution_DuplicateReverts() public {
        vm.startPrank(address(pm));
        oa.requestResolution(MKT, "");
        vm.expectRevert();
        oa.requestResolution(MKT, "");
        vm.stopPrank();
    }

    function test_ReceiveResult_OnlyRegisteredProvider() public {
        vm.prank(stranger);
        vm.expectRevert();
        oa.receiveResult(MKT, abi.encode(uint8(0)));
    }

    function test_FullFlow_ProviderCallbackResolvesPM() public {
        vm.prank(address(pm));
        oa.requestResolution(MKT, "");

        provider.pushResult(MKT, 1); // provider -> adapter.receiveResult -> pm.resolveMarket

        assertTrue(pm.resolved());
        assertEq(pm.lastMarket(), MKT);
        assertEq(pm.lastOutcome(), 1);
    }

    function test_DisputeWindow_DelegatesToProvider() public {
        assertFalse(oa.isDisputeWindowOpen(MKT));
        provider.setDisputeOpen(true);
        assertTrue(oa.isDisputeWindowOpen(MKT));
    }

    function test_SetOracleSource_RejectsNonProvider() public {
        vm.prank(admin);
        vm.expectRevert();
        oa.setOracleSource(keccak256("x"), address(0x1234));
    }
}
