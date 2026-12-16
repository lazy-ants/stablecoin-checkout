// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {Admin} from "../src/access/Admin.sol";
import {SafeTransfer} from "../src/libraries/SafeTransfer.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {NoReturnToken} from "./mocks/NoReturnToken.sol";
import {FalseReturnToken} from "./mocks/FalseReturnToken.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";

contract CheckoutRouterPayTest is RouterBase {
    event OrderPaid(
        address indexed merchant,
        bytes32 indexed orderId,
        address indexed payer,
        address token,
        uint256 amount,
        uint16 feeBps,
        uint64 settleAfter
    );

    function _pay() internal {
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_movesFundsIntoEscrow() public {
        _create();
        uint256 before = usd.balanceOf(payer);
        _pay();
        assertEq(usd.balanceOf(payer), before - PRICE);
        assertEq(usd.balanceOf(address(router)), PRICE);
        assertEq(router.totalEscrowed(address(usd)), PRICE);
        assertEq(usd.balanceOf(payout), 0, "merchant is not paid before the window closes");
        assertEq(usd.balanceOf(treasury), 0, "fee is not taken before the window closes");
    }

    function test_pay_recordsOrderState() public {
        _create();
        _pay();
        CheckoutRouter.Order memory o = router.getOrder(merchant, ORDER);
        assertEq(uint8(o.status), uint8(CheckoutRouter.Status.Paid));
        assertEq(o.payer, payer);
        assertEq(o.feeBps, FEE_BPS);
        assertEq(o.settleAfter, block.timestamp + WINDOW);
    }

    function test_pay_emitsEvent() public {
        _create();
        vm.expectEmit(true, true, true, true);
        emit OrderPaid(
            merchant, ORDER, payer, address(usd), PRICE, FEE_BPS, uint64(block.timestamp + WINDOW)
        );
        _pay();
    }

    function test_pay_allowedAtTheExpiryTimestamp() public {
        _create();
        vm.warp(block.timestamp + 1 hours);
        _pay();
        assertEq(uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Paid));
    }

    function test_pay_revertsAfterExpiry() public {
        _create();
        vm.warp(block.timestamp + 1 hours + 1);
        vm.prank(payer);
        vm.expectRevert(CheckoutRouter.OrderExpired.selector);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_revertsOnWrongAmount() public {
        _create();
        vm.startPrank(payer);
        vm.expectRevert(CheckoutRouter.AmountMismatch.selector);
        router.pay(merchant, ORDER, address(usd), PRICE - 1);
        vm.expectRevert(CheckoutRouter.AmountMismatch.selector);
        router.pay(merchant, ORDER, address(usd), PRICE + 1);
        vm.stopPrank();
    }

    function test_pay_revertsOnWrongToken() public {
        _create();
        MockERC20 other = new MockERC20();
        vm.prank(payer);
        vm.expectRevert(CheckoutRouter.TokenMismatch.selector);
        router.pay(merchant, ORDER, address(other), PRICE);
    }

    function test_pay_revertsForUnknownOrder() public {
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_cannotBePaidTwice() public {
        _create();
        _pay();
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Paid)
        );
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_cannotPayACancelledOrder() public {
        _create();
        vm.prank(merchant);
        router.cancelOrder(ORDER);
        vm.prank(payer);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Cancelled
            )
        );
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_revertsWithoutAllowance() public {
        _create();
        vm.prank(payer);
        usd.approve(address(router), PRICE - 1);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(usd)));
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_revertsWithInsufficientBalance() public {
        _create(ORDER, 20_000e6);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(usd)));
        router.pay(merchant, ORDER, address(usd), 20_000e6);
    }

    function test_pay_revertsWhilePaused() public {
        _create();
        vm.prank(owner);
        router.pause();
        vm.prank(payer);
        vm.expectRevert(Admin.ContractPaused.selector);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function test_pay_failedPaymentLeavesNoTraceInState() public {
        _create();
        vm.prank(payer);
        usd.approve(address(router), 0);
        vm.prank(payer);
        vm.expectRevert();
        router.pay(merchant, ORDER, address(usd), PRICE);
        assertEq(uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Open));
        assertEq(router.totalEscrowed(address(usd)), 0);
    }

    function test_pay_withATokenThatReturnsNothing() public {
        NoReturnToken tok = new NoReturnToken();
        tok.mint(payer, 1_000e6);
        vm.prank(payer);
        tok.approve(address(router), type(uint256).max);
        vm.prank(merchant);
        router.createOrder(ORDER, address(tok), 100e6, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        router.pay(merchant, ORDER, address(tok), 100e6);
        assertEq(tok.balanceOf(address(router)), 100e6);
    }

    function test_pay_revertsWhenTheTokenReturnsFalse() public {
        FalseReturnToken tok = new FalseReturnToken();
        vm.prank(merchant);
        router.createOrder(ORDER, address(tok), 100e6, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(tok)));
        router.pay(merchant, ORDER, address(tok), 100e6);
    }

    function test_pay_rejectsFeeOnTransferTokens() public {
        FeeOnTransferToken tok = new FeeOnTransferToken();
        tok.mint(payer, 1_000e6);
        vm.prank(payer);
        tok.approve(address(router), type(uint256).max);
        vm.prank(merchant);
        router.createOrder(ORDER, address(tok), 100e6, uint64(block.timestamp + 1 hours));
        vm.prank(payer);
        vm.expectRevert(CheckoutRouter.FeeOnTransferToken.selector);
        router.pay(merchant, ORDER, address(tok), 100e6);
        assertEq(tok.balanceOf(payer), 1_000e6, "the whole payment is rolled back");
    }

    function test_pay_blocksReentrancyFromTheToken() public {
        ReentrantToken tok = new ReentrantToken();
        tok.mint(payer, 1_000e6);
        vm.prank(payer);
        tok.approve(address(router), type(uint256).max);
        vm.startPrank(merchant);
        router.createOrder(ORDER, address(tok), 100e6, uint64(block.timestamp + 1 hours));
        router.createOrder(
            keccak256("order-2"), address(tok), 100e6, uint64(block.timestamp + 1 hours)
        );
        vm.stopPrank();

        tok.arm(
            address(router),
            abi.encodeCall(router.pay, (merchant, keccak256("order-2"), address(tok), 100e6))
        );
        vm.prank(payer);
        router.pay(merchant, ORDER, address(tok), 100e6);

        assertTrue(tok.reentered());
        assertFalse(tok.reentrySucceeded(), "the nested payment must be rejected");
        assertEq(bytes4(tok.reentryResult()), CheckoutRouter.Reentrancy.selector);
        assertEq(router.totalEscrowed(address(tok)), 100e6);
    }
}
