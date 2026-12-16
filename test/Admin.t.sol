// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Admin} from "../src/access/Admin.sol";

contract AdminHarness is Admin {
    constructor(address initialOwner) Admin(initialOwner) {}

    function guarded() external view whenNotPaused returns (bool) {
        return true;
    }
}

contract AdminTest is Test {
    AdminHarness internal admin;
    address internal owner = address(0xA0);
    address internal next = address(0xBEEF);
    address internal stranger = address(0xBAD);

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event Paused(address indexed account);
    event Unpaused(address indexed account);

    function setUp() public {
        admin = new AdminHarness(owner);
    }

    function test_constructor_setsOwner() public view {
        assertEq(admin.owner(), owner);
        assertEq(admin.pendingOwner(), address(0));
        assertFalse(admin.paused());
    }

    function test_constructor_revertsOnZeroOwner() public {
        vm.expectRevert(Admin.ZeroAddress.selector);
        new AdminHarness(address(0));
    }

    function test_transferOwnership_isTwoStep() public {
        vm.prank(owner);
        vm.expectEmit(true, true, false, false);
        emit OwnershipTransferStarted(owner, next);
        admin.transferOwnership(next);
        assertEq(admin.owner(), owner, "owner unchanged until accepted");
        assertEq(admin.pendingOwner(), next);

        vm.prank(next);
        vm.expectEmit(true, true, false, false);
        emit OwnershipTransferred(owner, next);
        admin.acceptOwnership();
        assertEq(admin.owner(), next);
        assertEq(admin.pendingOwner(), address(0));
    }

    function test_transferOwnership_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        admin.transferOwnership(next);
    }

    function test_acceptOwnership_onlyPendingOwner() public {
        vm.prank(owner);
        admin.transferOwnership(next);
        vm.prank(stranger);
        vm.expectRevert(Admin.NotPendingOwner.selector);
        admin.acceptOwnership();
    }

    function test_acceptOwnership_revertsWithoutNomination() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotPendingOwner.selector);
        admin.acceptOwnership();
    }

    function test_transferOwnership_zeroCancelsNomination() public {
        vm.startPrank(owner);
        admin.transferOwnership(next);
        admin.transferOwnership(address(0));
        vm.stopPrank();
        vm.prank(next);
        vm.expectRevert(Admin.NotPendingOwner.selector);
        admin.acceptOwnership();
    }

    function test_oldOwnerLosesAccessAfterHandover() public {
        vm.prank(owner);
        admin.transferOwnership(next);
        vm.prank(next);
        admin.acceptOwnership();
        vm.prank(owner);
        vm.expectRevert(Admin.NotOwner.selector);
        admin.pause();
    }

    function test_pause_blocksGuardedFunctions() public {
        assertTrue(admin.guarded());
        vm.prank(owner);
        vm.expectEmit(true, false, false, false);
        emit Paused(owner);
        admin.pause();
        assertTrue(admin.paused());
        vm.expectRevert(Admin.ContractPaused.selector);
        admin.guarded();
    }

    function test_unpause_restoresGuardedFunctions() public {
        vm.startPrank(owner);
        admin.pause();
        vm.expectEmit(true, false, false, false);
        emit Unpaused(owner);
        admin.unpause();
        vm.stopPrank();
        assertTrue(admin.guarded());
    }

    function test_pause_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        admin.pause();
    }

    function test_unpause_onlyOwner() public {
        vm.prank(owner);
        admin.pause();
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        admin.unpause();
    }

    function test_pause_twiceReverts() public {
        vm.startPrank(owner);
        admin.pause();
        vm.expectRevert(Admin.ContractPaused.selector);
        admin.pause();
        vm.stopPrank();
    }

    function test_unpause_whenNotPausedReverts() public {
        vm.prank(owner);
        vm.expectRevert(Admin.NotPaused.selector);
        admin.unpause();
    }
}
