// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {SafeTransfer} from "../src/libraries/SafeTransfer.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {NoReturnToken} from "./mocks/NoReturnToken.sol";
import {FalseReturnToken} from "./mocks/FalseReturnToken.sol";

contract SafeTransferHarness {
    function send(address token, address to, uint256 amount) external {
        SafeTransfer.safeTransfer(token, to, amount);
    }

    function pull(address token, address from, address to, uint256 amount) external {
        SafeTransfer.safeTransferFrom(token, from, to, amount);
    }
}

contract SafeTransferTest is Test {
    SafeTransferHarness internal h;
    MockERC20 internal std;
    NoReturnToken internal noRet;
    FalseReturnToken internal falseTok;
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    function setUp() public {
        h = new SafeTransferHarness();
        std = new MockERC20();
        noRet = new NoReturnToken();
        falseTok = new FalseReturnToken();
    }

    function test_transfer_standardToken() public {
        std.mint(address(h), 100);
        h.send(address(std), bob, 40);
        assertEq(std.balanceOf(bob), 40);
        assertEq(std.balanceOf(address(h)), 60);
    }

    function test_transfer_tokenReturningNothing() public {
        noRet.mint(address(h), 100);
        h.send(address(noRet), bob, 40);
        assertEq(noRet.balanceOf(bob), 40);
    }

    function test_transferFrom_standardToken() public {
        std.mint(alice, 100);
        vm.prank(alice);
        std.approve(address(h), 70);
        h.pull(address(std), alice, bob, 70);
        assertEq(std.balanceOf(bob), 70);
        assertEq(std.allowance(alice, address(h)), 0);
    }

    function test_transferFrom_tokenReturningNothing() public {
        noRet.mint(alice, 100);
        vm.prank(alice);
        noRet.approve(address(h), 100);
        h.pull(address(noRet), alice, bob, 55);
        assertEq(noRet.balanceOf(bob), 55);
    }

    function test_transfer_revertsWhenTokenReturnsFalse() public {
        vm.expectRevert(
            abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(falseTok))
        );
        h.send(address(falseTok), bob, 1);
    }

    function test_transferFrom_revertsWhenTokenReturnsFalse() public {
        vm.expectRevert(
            abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(falseTok))
        );
        h.pull(address(falseTok), alice, bob, 1);
    }

    function test_transfer_revertsWhenTokenReverts() public {
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(std)));
        h.send(address(std), bob, 1); // harness holds nothing
    }

    function test_transferFrom_revertsWithoutAllowance() public {
        std.mint(alice, 10);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(std)));
        h.pull(address(std), alice, bob, 10);
    }

    function test_transfer_revertsForAddressWithoutCode() public {
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.NotAContract.selector, address(0xDEAD)));
        h.send(address(0xDEAD), bob, 1);
    }

    function test_transferFrom_revertsForAddressWithoutCode() public {
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.NotAContract.selector, address(0xDEAD)));
        h.pull(address(0xDEAD), alice, bob, 1);
    }

    function testFuzz_transfer_movesExactAmount(uint128 minted, uint128 sent) public {
        sent = uint128(bound(sent, 0, minted));
        std.mint(address(h), minted);
        h.send(address(std), bob, sent);
        assertEq(std.balanceOf(bob), sent);
        assertEq(std.balanceOf(address(h)), uint256(minted) - sent);
    }
}
