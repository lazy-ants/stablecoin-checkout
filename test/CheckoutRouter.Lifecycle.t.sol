// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {SafeTransfer} from "../src/libraries/SafeTransfer.sol";
import {NoReturnToken} from "./mocks/NoReturnToken.sol";

contract CheckoutRouterLifecycleTest is RouterBase {
    event OrderRefunded(
        address indexed merchant, bytes32 indexed orderId, address indexed payer, uint256 amount
    );
    event OrderSettled(
        address indexed merchant,
        bytes32 indexed orderId,
        address payout,
        uint256 net,
        address feeRecipient,
        uint256 fee
    );

    function _paid() internal {
        _create();
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    // --- refund ------------------------------------------------------------------------------

    function test_refund_returnsTheFullAmountToThePayer() public {
        _paid();
        uint256 before = usd.balanceOf(payer);
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(usd.balanceOf(payer), before + PRICE);
        assertEq(usd.balanceOf(address(router)), 0);
        assertEq(router.totalEscrowed(address(usd)), 0);
        assertEq(usd.balanceOf(treasury), 0, "no fee on a refunded order");
    }

    function test_refund_marksTheOrderAndEmits() public {
        _paid();
        vm.prank(merchant);
        vm.expectEmit(true, true, true, true);
        emit OrderRefunded(merchant, ORDER, payer, PRICE);
        router.refund(ORDER);
        assertEq(
            uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Refunded)
        );
    }

    function test_refund_isOnlyForTheOrdersMerchant() public {
        _paid();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.refund(ORDER);
    }

    function test_refund_payerCannotRefundThemselves() public {
        _paid();
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.refund(ORDER);
    }

    function test_refund_worksInTheLastSecondOfTheWindow() public {
        _paid();
        vm.warp(block.timestamp + WINDOW - 1);
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(
            uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Refunded)
        );
    }

    function test_refund_revertsOnceTheWindowCloses() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.RefundWindowClosed.selector);
        router.refund(ORDER);
    }

    function test_refund_revertsForAnOpenOrder() public {
        _create();
        vm.prank(merchant);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Open)
        );
        router.refund(ORDER);
    }

    function test_refund_cannotHappenTwice() public {
        _paid();
        vm.startPrank(merchant);
        router.refund(ORDER);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Refunded
            )
        );
        router.refund(ORDER);
        vm.stopPrank();
    }

    function test_refund_worksWhilePaused() public {
        _paid();
        vm.prank(owner);
        router.pause();
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(usd.balanceOf(address(router)), 0);
    }

    function test_refund_orderCannotBePaidAgain() public {
        _paid();
        vm.prank(merchant);
        router.refund(ORDER);
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Refunded
            )
        );
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_refund_goesToThePayerNotTheMerchant() public {
        _paid();
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(usd.balanceOf(merchant), 0);
        assertEq(usd.balanceOf(payout), 0);
    }

    // --- settle ------------------------------------------------------------------------------

    function test_settle_splitsFeeAndNetAtomically() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        uint256 fee = (PRICE * FEE_BPS) / 10_000; // 2.5 USD
        assertEq(usd.balanceOf(treasury), fee);
        assertEq(usd.balanceOf(payout), PRICE - fee);
        assertEq(usd.balanceOf(address(router)), 0);
        assertEq(router.totalEscrowed(address(usd)), 0);
    }

    function test_settle_emitsEvent() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        vm.expectEmit(true, true, false, true);
        emit OrderSettled(merchant, ORDER, payout, 247_500_000, treasury, 2_500_000);
        router.settle(merchant, ORDER);
        assertEq(
            uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Settled)
        );
    }

    function test_settle_revertsWhileTheWindowIsOpen() public {
        _paid();
        vm.warp(block.timestamp + WINDOW - 1);
        vm.expectRevert(CheckoutRouter.RefundWindowOpen.selector);
        router.settle(merchant, ORDER);
    }

    function test_settle_canBeTriggeredByAnyone() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        vm.prank(stranger);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(stranger), 0, "the caller receives nothing");
        assertGt(usd.balanceOf(payout), 0);
    }

    function test_settle_cannotHappenTwice() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Settled
            )
        );
        router.settle(merchant, ORDER);
    }

    function test_settle_revertsForAnOpenOrder() public {
        _create();
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Open)
        );
        router.settle(merchant, ORDER);
    }

    function test_settle_revertsForARefundedOrder() public {
        _paid();
        vm.prank(merchant);
        router.refund(ORDER);
        vm.warp(block.timestamp + WINDOW);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Refunded
            )
        );
        router.settle(merchant, ORDER);
    }

    function test_settle_cannotBeUsedForAnotherMerchantsOrder() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.settle(stranger, ORDER);
    }

    function test_settle_usesThePayoutAddressAtSettlementTime() public {
        _paid();
        vm.prank(merchant);
        router.updatePayout(address(0x4242));
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(payout), 0);
        assertGt(usd.balanceOf(address(0x4242)), 0);
    }

    function test_settle_worksWhilePaused() public {
        _paid();
        vm.prank(owner);
        router.pause();
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertGt(usd.balanceOf(payout), 0);
    }

    function test_settle_withAZeroFeeSendsEverythingToTheMerchant() public {
        CheckoutRouter free = new CheckoutRouter(owner, treasury, 0, WINDOW);
        vm.prank(merchant);
        free.registerMerchant(payout);
        vm.prank(payer);
        usd.approve(address(free), type(uint256).max);
        vm.prank(merchant);
        free.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        free.pay(merchant, ORDER, address(usd), PRICE);
        vm.warp(block.timestamp + WINDOW);
        free.settle(merchant, ORDER);
        assertEq(usd.balanceOf(payout), PRICE);
        assertEq(usd.balanceOf(treasury), 0);
    }

    function test_settle_withAZeroRefundWindowIsImmediate() public {
        CheckoutRouter instant = new CheckoutRouter(owner, treasury, FEE_BPS, 0);
        vm.prank(merchant);
        instant.registerMerchant(payout);
        vm.prank(payer);
        usd.approve(address(instant), type(uint256).max);
        vm.prank(merchant);
        instant.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        instant.pay(merchant, ORDER, address(usd), PRICE);

        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.RefundWindowClosed.selector);
        instant.refund(ORDER);
        instant.settle(merchant, ORDER);
        assertGt(usd.balanceOf(payout), 0);
    }

    function test_settle_withATokenThatReturnsNothing() public {
        NoReturnToken tok = new NoReturnToken();
        tok.mint(payer, 1_000e6);
        vm.prank(payer);
        tok.approve(address(router), type(uint256).max);
        vm.prank(merchant);
        router.createOrder(ORDER, address(tok), 100e6, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        router.pay(merchant, ORDER, address(tok), 100e6);
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(tok.balanceOf(treasury), 1e6);
        assertEq(tok.balanceOf(payout), 99e6);
    }

    function test_settle_revertsAndKeepsStateWhenAPayoutTransferFails() public {
        _paid();
        vm.warp(block.timestamp + WINDOW);
        // Drain the router so the payout transfer fails, then confirm nothing was marked settled.
        uint256 held = usd.balanceOf(address(router));
        vm.prank(address(router));
        usd.transfer(address(0xdead), held);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(usd)));
        router.settle(merchant, ORDER);
        assertEq(uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Paid));
    }

    // --- rounding ----------------------------------------------------------------------------

    function test_splitAmount_roundsTheFeeDown() public view {
        (uint256 fee, uint256 net) = router.splitAmount(199, 100); // 1.99 -> 1
        assertEq(fee, 1);
        assertEq(net, 198);
    }

    function test_splitAmount_tinyAmountsPayNoFee() public view {
        (uint256 fee, uint256 net) = router.splitAmount(99, 100);
        assertEq(fee, 0);
        assertEq(net, 99);
    }

    function test_splitAmount_atTheMaximumFee() public view {
        (uint256 fee, uint256 net) = router.splitAmount(1_000_000, 500);
        assertEq(fee, 50_000);
        assertEq(net, 950_000);
    }

    function test_pausedRouterStillAllowsTheOwnerToUnpauseAndResume() public {
        vm.startPrank(owner);
        router.pause();
        router.unpause();
        vm.stopPrank();
        _paid();
        assertEq(usd.balanceOf(address(router)), PRICE);
    }

    function test_merchantCannotSettleItsOwnOrderEarlyByUpdatingState() public {
        _paid();
        vm.prank(merchant);
        router.updatePayout(address(0x4242));
        vm.expectRevert(CheckoutRouter.RefundWindowOpen.selector);
        router.settle(merchant, ORDER);
    }
}
