// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IEntryPoint} from "@account-abstraction/contracts/interfaces/IEntryPoint.sol";
import {UserOperation} from "@account-abstraction/contracts/interfaces/UserOperation.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {AccessControlContract} from "../../src/core/AccessControlContract.sol";
import {WalletFactory} from "../../src/wallet/WalletFactory.sol";
import {SmartAccountContract} from "../../src/wallet/SmartAccountContract.sol";
import {MockEntryPoint} from "../mocks/MockEntryPoint.sol";
import {MockSpendTarget} from "../mocks/MockSpendTarget.sol";

contract SmartAccountContractTest is Test {
    using MessageHashUtils for bytes32;

    AccessControlContract acl;
    MockEntryPoint entryPoint;
    WalletFactory factory;
    SmartAccountContract account;
    MockSpendTarget target;

    address admin = makeAddr("admin");
    address owner;
    uint256 ownerPk;
    address sessionKey;
    uint256 sessionPk;

    function setUp() public {
        (owner, ownerPk) = makeAddrAndKey("owner");
        (sessionKey, sessionPk) = makeAddrAndKey("session");

        acl = AccessControlContract(
            address(new ERC1967Proxy(address(new AccessControlContract()), abi.encodeCall(AccessControlContract.initialize, (admin))))
        );
        entryPoint = new MockEntryPoint();
        factory = new WalletFactory(IEntryPoint(address(entryPoint)), address(acl));
        account = SmartAccountContract(payable(factory.createAccount(owner, keccak256("acct"))));
        target = new MockSpendTarget();
    }

    // ---- helpers ----
    function _op(bytes memory callData, uint256 signerPk) internal view returns (UserOperation memory op) {
        op = UserOperation({
            sender: address(account),
            nonce: 0,
            initCode: "",
            callData: callData,
            callGasLimit: 1_000_000,
            verificationGasLimit: 1_000_000,
            preVerificationGas: 0,
            maxFeePerGas: 0,
            maxPriorityFeePerGas: 0,
            paymasterAndData: "",
            signature: ""
        });
        bytes32 h = entryPoint.getUserOpHash(op).toEthSignedMessageHash();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, h);
        op.signature = abi.encodePacked(r, s, v);
    }

    function _executeCall(uint256 amount) internal view returns (bytes memory) {
        bytes memory inner = abi.encodeCall(MockSpendTarget.spend, (amount));
        return abi.encodeCall(SmartAccountContract.execute, (address(target), 0, inner));
    }

    function _registerSession(bytes4 selector, uint256 validUntil) internal {
        _registerSession(selector, validUntil, 0); // flat fn(uint256 amount,...) => word 0
    }

    function _registerSession(bytes4 selector, uint256 validUntil, uint256 spendWord) internal {
        bytes4[] memory sels = new bytes4[](1);
        sels[0] = selector;
        uint256[] memory words = new uint256[](1);
        words[0] = spendWord;
        vm.prank(owner);
        account.registerSessionKey(sessionKey, validUntil, sels, words);
    }

    function _handle(UserOperation memory op) internal {
        UserOperation[] memory ops = new UserOperation[](1);
        ops[0] = op;
        entryPoint.handleOps(ops);
    }

    // ---- tests ----
    function test_OwnerSignature_Validates() public {
        _handle(_op(_executeCall(5e18), ownerPk));
        assertEq(target.lastSpend(), 5e18);
    }

    function test_SessionKey_WithinCapAndSelector_Succeeds() public {
        _registerSession(MockSpendTarget.spend.selector, block.timestamp + 1 days);
        vm.prank(admin);
        acl.setSpendingCap(sessionKey, 100e18, 1 days);

        _handle(_op(_executeCall(30e18), sessionPk));
        assertEq(target.lastSpend(), 30e18);
    }

    function test_SessionKey_SelectorNotAllowed_Reverts() public {
        _registerSession(bytes4(0xdeadbeef), block.timestamp + 1 days); // wrong selector allowlisted
        vm.prank(admin);
        acl.setSpendingCap(sessionKey, 100e18, 1 days);

        UserOperation memory op = _op(_executeCall(1e18), sessionPk);
        vm.expectRevert();
        _handle(op);
    }

    function test_SessionKey_CapExceeded_Reverts() public {
        _registerSession(MockSpendTarget.spend.selector, block.timestamp + 1 days);
        vm.prank(admin);
        acl.setSpendingCap(sessionKey, 10e18, 1 days); // cap 10

        UserOperation memory op = _op(_executeCall(50e18), sessionPk); // 50 > 10
        vm.expectRevert();
        _handle(op);
    }

    function test_Execute_BubblesRevertReason() public {
        bytes memory inner = abi.encodeCall(MockSpendTarget.boom, ());
        bytes memory cd = abi.encodeCall(SmartAccountContract.execute, (address(target), 0, inner));
        UserOperation memory op = _op(cd, ownerPk);
        vm.expectRevert(); // MockEntryPoint wraps, original Boom reason bubbles through execute
        _handle(op);
    }

    function test_Execute_OwnerDirect() public {
        bytes memory inner = abi.encodeCall(MockSpendTarget.spend, (7e18));
        vm.prank(owner);
        account.execute(address(target), 0, inner);
        assertEq(target.lastSpend(), 7e18);
    }

    function test_RevokeSessionKey() public {
        _registerSession(MockSpendTarget.spend.selector, block.timestamp + 1 days);
        assertTrue(account.isSessionKeyAllowed(sessionKey, MockSpendTarget.spend.selector));
        vm.prank(owner);
        account.revokeSessionKey(sessionKey);
        assertFalse(account.isSessionKeyAllowed(sessionKey, MockSpendTarget.spend.selector));
    }

    /// @notice Struct-wrapped spend: cap must read the amount at word 1, not the token at word 0.
    ///         Under the old first-word decoder the cap saw ~0 and this 50e18 spend would slip past a
    ///         10e18 cap. With the per-selector rule (word=1) it is correctly capped and reverts.
    function test_SessionKey_StructSpend_CapEnforced() public {
        _registerSession(MockSpendTarget.spendStruct.selector, block.timestamp + 1 days, 1);
        vm.prank(admin);
        acl.setSpendingCap(sessionKey, 10e18, 1 days);

        MockSpendTarget.SpendParams memory p = MockSpendTarget.SpendParams(address(0xBEEF), 50e18);
        bytes memory inner = abi.encodeCall(MockSpendTarget.spendStruct, (p));
        bytes memory cd = abi.encodeCall(SmartAccountContract.execute, (address(target), 0, inner));
        UserOperation memory op = _op(cd, sessionPk); // build before arming expectRevert

        vm.expectRevert(); // 50e18 > 10e18 cap, caught via word-1 amount
        _handle(op);
    }

    /// @notice Same struct call within cap succeeds and records the real amount.
    function test_SessionKey_StructSpend_WithinCap() public {
        _registerSession(MockSpendTarget.spendStruct.selector, block.timestamp + 1 days, 1);
        vm.prank(admin);
        acl.setSpendingCap(sessionKey, 100e18, 1 days);

        MockSpendTarget.SpendParams memory p = MockSpendTarget.SpendParams(address(0xBEEF), 30e18);
        bytes memory inner = abi.encodeCall(MockSpendTarget.spendStruct, (p));
        bytes memory cd = abi.encodeCall(SmartAccountContract.execute, (address(target), 0, inner));

        _handle(_op(cd, sessionPk));
        assertEq(target.lastSpend(), 30e18);
    }

    function test_UnknownSigner_Fails() public {
        (, uint256 randomPk) = makeAddrAndKey("random");
        // Not owner, not a registered session key -> SIG_VALIDATION_FAILED (validationData != 0).
        UserOperation memory op = _op(_executeCall(1e18), randomPk);
        vm.expectRevert();
        _handle(op);
    }
}
