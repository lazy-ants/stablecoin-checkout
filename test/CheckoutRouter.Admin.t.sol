// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {Admin} from "../src/access/Admin.sol";
import {NoReturnToken} from "./mocks/NoReturnToken.sol";

contract CheckoutRouterAdminTest is RouterBase {
    event FeeUpdated(uint16 previousBps, uint16 newBps);
    event FeeRecipientUpdated(address indexed previousRecipient, address indexed newRecipient);
    event MerchantFeeRecipientSet(address indexed merchant, address indexed recipient);
    event RefundWindowUpdated(uint64 previousWindow, uint64 newWindow);
    event ExcessSwept(address indexed token, address indexed to, uint256 amount);

    function _paid() internal {
        _create();
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    // --- fee ---------------------------------------------------------------------------------

    function test_setFeeBps_updatesAndEmits() public {
        vm.prank(owner);
        vm.expectEmit(false, false, false, true);
        emit FeeUpdated(FEE_BPS, 250);
        router.setFeeBps(250);
        assertEq(router.feeBps(), 250);
    }

    function test_setFeeBps_acceptsZeroAndTheCap() public {
        vm.startPrank(owner);
        router.setFeeBps(0);
        router.setFeeBps(500);
        vm.stopPrank();
        assertEq(router.feeBps(), 500);
    }

    function test_setFeeBps_revertsAboveTheCap() public {
        vm.prank(owner);
        vm.expectRevert(CheckoutRouter.InvalidFee.selector);
        router.setFeeBps(501);
    }

    function test_setFeeBps_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        router.setFeeBps(10);
    }

    function test_feeChange_doesNotAffectOrdersAlreadyPaid() public {
        _paid();
        vm.prank(owner);
        router.setFeeBps(500);
        assertEq(router.getOrder(merchant, ORDER).feeBps, FEE_BPS);
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(treasury), (PRICE * FEE_BPS) / 10_000);
    }

    function test_feeChange_appliesToNewOrders() public {
        vm.prank(owner);
        router.setFeeBps(500);
        _paid();
        assertEq(router.getOrder(merchant, ORDER).feeBps, 500);
    }

    // --- fee recipient -----------------------------------------------------------------------

    function test_setFeeRecipient_updatesAndEmits() public {
        vm.prank(owner);
        vm.expectEmit(true, true, false, false);
        emit FeeRecipientUpdated(treasury, address(0x7777));
        router.setFeeRecipient(address(0x7777));
        assertEq(router.feeRecipient(), address(0x7777));
    }

    function test_setFeeRecipient_revertsOnZero() public {
        vm.prank(owner);
        vm.expectRevert(Admin.ZeroAddress.selector);
        router.setFeeRecipient(address(0));
    }

    function test_setFeeRecipient_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        router.setFeeRecipient(address(0x7777));
    }

    function test_feeRecipientChange_appliesAtSettlement() public {
        _paid();
        vm.prank(owner);
        router.setFeeRecipient(address(0x7777));
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(address(0x7777)), (PRICE * FEE_BPS) / 10_000);
        assertEq(usd.balanceOf(treasury), 0);
    }

    function test_merchantFeeRecipient_overridesTheDefault() public {
        address reseller = address(0x5E11);
        vm.prank(owner);
        vm.expectEmit(true, true, false, false);
        emit MerchantFeeRecipientSet(merchant, reseller);
        router.setMerchantFeeRecipient(merchant, reseller);
        assertEq(router.feeRecipientFor(merchant), reseller);

        _paid();
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(reseller), (PRICE * FEE_BPS) / 10_000);
        assertEq(usd.balanceOf(treasury), 0);
    }

    function test_merchantFeeRecipient_zeroRestoresTheDefault() public {
        vm.startPrank(owner);
        router.setMerchantFeeRecipient(merchant, address(0x5E11));
        router.setMerchantFeeRecipient(merchant, address(0));
        vm.stopPrank();
        assertEq(router.feeRecipientFor(merchant), treasury);
    }

    function test_merchantFeeRecipient_otherMerchantsKeepTheDefault() public {
        vm.prank(owner);
        router.setMerchantFeeRecipient(merchant, address(0x5E11));
        assertEq(router.feeRecipientFor(stranger), treasury);
    }

    function test_merchantFeeRecipient_merchantsCannotSetItThemselves() public {
        vm.prank(merchant);
        vm.expectRevert(Admin.NotOwner.selector);
        router.setMerchantFeeRecipient(merchant, merchant);
    }

    // --- refund window -----------------------------------------------------------------------

    function test_setRefundWindow_updatesAndEmits() public {
        vm.prank(owner);
        vm.expectEmit(false, false, false, true);
        emit RefundWindowUpdated(WINDOW, 3 days);
        router.setRefundWindow(3 days);
        assertEq(router.refundWindow(), 3 days);
    }

    function test_setRefundWindow_revertsAboveTheCap() public {
        vm.prank(owner);
        vm.expectRevert(CheckoutRouter.InvalidRefundWindow.selector);
        router.setRefundWindow(30 days + 1);
    }

    function test_setRefundWindow_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        router.setRefundWindow(1 days);
    }

    function test_refundWindowChange_doesNotAffectOrdersAlreadyPaid() public {
        _paid();
        uint64 settleAfter = router.getOrder(merchant, ORDER).settleAfter;
        vm.prank(owner);
        router.setRefundWindow(30 days);
        assertEq(router.getOrder(merchant, ORDER).settleAfter, settleAfter);
    }

    function test_refundWindowChange_appliesToNewOrders() public {
        vm.prank(owner);
        router.setRefundWindow(7 days);
        _paid();
        assertEq(router.getOrder(merchant, ORDER).settleAfter, block.timestamp + 7 days);
    }

    // --- sweep -------------------------------------------------------------------------------

    function test_sweepExcess_recoversTokensSentByMistake() public {
        usd.mint(address(router), 77e6);
        vm.prank(owner);
        vm.expectEmit(true, true, false, true);
        emit ExcessSwept(address(usd), address(0x7777), 77e6);
        router.sweepExcess(address(usd), address(0x7777));
        assertEq(usd.balanceOf(address(0x7777)), 77e6);
    }

    function test_sweepExcess_neverTouchesEscrowedFunds() public {
        _paid();
        usd.mint(address(router), 5e6);
        vm.prank(owner);
        router.sweepExcess(address(usd), address(0x7777));
        assertEq(usd.balanceOf(address(0x7777)), 5e6);
        assertEq(usd.balanceOf(address(router)), PRICE);
        assertEq(router.totalEscrowed(address(usd)), PRICE);
    }

    function test_sweepExcess_revertsWhenThereIsNothingExtra() public {
        _paid();
        vm.prank(owner);
        vm.expectRevert(CheckoutRouter.NothingToSweep.selector);
        router.sweepExcess(address(usd), address(0x7777));
    }

    function test_sweepExcess_revertsOnZeroDestination() public {
        usd.mint(address(router), 1e6);
        vm.prank(owner);
        vm.expectRevert(Admin.ZeroAddress.selector);
        router.sweepExcess(address(usd), address(0));
    }

    function test_sweepExcess_onlyOwner() public {
        usd.mint(address(router), 1e6);
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        router.sweepExcess(address(usd), stranger);
    }

    function test_sweepExcess_worksForTokensReturningNothing() public {
        NoReturnToken tok = new NoReturnToken();
        tok.mint(address(router), 9e6);
        vm.prank(owner);
        router.sweepExcess(address(tok), address(0x7777));
        assertEq(tok.balanceOf(address(0x7777)), 9e6);
    }

    // --- ownership and pause -----------------------------------------------------------------

    function test_pause_blocksNewOrdersAndPaymentsOnly() public {
        _create();
        vm.prank(owner);
        router.pause();

        vm.prank(payer);
        vm.expectRevert(Admin.ContractPaused.selector);
        router.pay(merchant, ORDER, address(usd), PRICE);

        vm.prank(merchant);
        vm.expectRevert(Admin.ContractPaused.selector);
        router.createOrder(keccak256("two"), address(usd), PRICE, uint64(block.timestamp + 1 hours));

        // Cancelling and registering stay available.
        vm.prank(merchant);
        router.cancelOrder(ORDER);
    }

    function test_newOwnerCanAdministerAfterHandover() public {
        vm.prank(owner);
        router.transferOwnership(address(0x0E));
        vm.prank(address(0x0E));
        router.acceptOwnership();
        vm.prank(address(0x0E));
        router.setFeeBps(200);
        assertEq(router.feeBps(), 200);
        vm.prank(owner);
        vm.expectRevert(Admin.NotOwner.selector);
        router.setFeeBps(100);
    }
}
