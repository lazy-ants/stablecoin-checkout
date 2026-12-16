// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {Admin} from "../src/access/Admin.sol";

contract CheckoutRouterOrdersTest is RouterBase {
    event MerchantRegistered(address indexed merchant, address indexed payout);
    event PayoutUpdated(address indexed merchant, address indexed payout);
    event OrderCreated(
        address indexed merchant,
        bytes32 indexed orderId,
        address token,
        uint256 amount,
        uint64 expiresAt
    );
    event OrderCancelled(address indexed merchant, bytes32 indexed orderId);

    // --- constructor -------------------------------------------------------------------------

    function test_constructor_storesConfig() public view {
        assertEq(router.owner(), owner);
        assertEq(router.feeRecipient(), treasury);
        assertEq(router.feeBps(), FEE_BPS);
        assertEq(router.refundWindow(), WINDOW);
    }

    function test_constructor_revertsOnZeroFeeRecipient() public {
        vm.expectRevert(Admin.ZeroAddress.selector);
        new CheckoutRouter(owner, address(0), FEE_BPS, WINDOW);
    }

    function test_constructor_revertsWhenFeeAboveCap() public {
        vm.expectRevert(CheckoutRouter.InvalidFee.selector);
        new CheckoutRouter(owner, treasury, 501, WINDOW);
    }

    function test_constructor_acceptsFeeAtCap() public {
        CheckoutRouter r = new CheckoutRouter(owner, treasury, 500, WINDOW);
        assertEq(r.feeBps(), 500);
    }

    function test_constructor_revertsWhenWindowAboveCap() public {
        vm.expectRevert(CheckoutRouter.InvalidRefundWindow.selector);
        new CheckoutRouter(owner, treasury, FEE_BPS, 30 days + 1);
    }

    // --- merchants ---------------------------------------------------------------------------

    function test_registerMerchant_storesPayout() public {
        address other = address(0x0707);
        vm.prank(other);
        vm.expectEmit(true, true, false, false);
        emit MerchantRegistered(other, address(0x1234));
        router.registerMerchant(address(0x1234));
        assertEq(router.payoutOf(other), address(0x1234));
    }

    function test_registerMerchant_revertsOnZeroPayout() public {
        vm.prank(stranger);
        vm.expectRevert(Admin.ZeroAddress.selector);
        router.registerMerchant(address(0));
    }

    function test_registerMerchant_revertsWhenAlreadyRegistered() public {
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.AlreadyRegistered.selector);
        router.registerMerchant(address(0x1));
    }

    function test_updatePayout_changesDestination() public {
        vm.prank(merchant);
        vm.expectEmit(true, true, false, false);
        emit PayoutUpdated(merchant, address(0x4242));
        router.updatePayout(address(0x4242));
        assertEq(router.payoutOf(merchant), address(0x4242));
    }

    function test_updatePayout_revertsWhenNotRegistered() public {
        vm.prank(stranger);
        vm.expectRevert(CheckoutRouter.NotRegistered.selector);
        router.updatePayout(address(0x1));
    }

    function test_updatePayout_revertsOnZeroAddress() public {
        vm.prank(merchant);
        vm.expectRevert(Admin.ZeroAddress.selector);
        router.updatePayout(address(0));
    }

    // --- createOrder -------------------------------------------------------------------------

    function test_createOrder_storesOpenOrder() public {
        uint64 expiry = uint64(block.timestamp + 1 hours);
        vm.prank(merchant);
        vm.expectEmit(true, true, false, true);
        emit OrderCreated(merchant, ORDER, address(usd), PRICE, expiry);
        router.createOrder(ORDER, address(usd), PRICE, expiry);

        CheckoutRouter.Order memory o = router.getOrder(merchant, ORDER);
        assertEq(o.merchant, merchant);
        assertEq(o.token, address(usd));
        assertEq(o.amount, PRICE);
        assertEq(o.expiresAt, expiry);
        assertEq(uint8(o.status), uint8(CheckoutRouter.Status.Open));
        assertEq(o.payer, address(0));
    }

    function test_createOrder_revertsForUnregisteredMerchant() public {
        vm.prank(stranger);
        vm.expectRevert(CheckoutRouter.NotRegistered.selector);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1));
    }

    function test_createOrder_revertsOnZeroOrderId() public {
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.InvalidOrder.selector);
        router.createOrder(bytes32(0), address(usd), PRICE, uint64(block.timestamp + 1));
    }

    function test_createOrder_revertsOnZeroToken() public {
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.InvalidOrder.selector);
        router.createOrder(ORDER, address(0), PRICE, uint64(block.timestamp + 1));
    }

    function test_createOrder_revertsOnZeroAmount() public {
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.InvalidOrder.selector);
        router.createOrder(ORDER, address(usd), 0, uint64(block.timestamp + 1));
    }

    function test_createOrder_revertsWhenAlreadyExpired() public {
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.InvalidOrder.selector);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp));
    }

    function test_createOrder_revertsOnDuplicateId() public {
        _create();
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.OrderExists.selector);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1 hours));
    }

    function test_createOrder_sameIdIsIndependentPerMerchant() public {
        address other = address(0x0707);
        vm.prank(other);
        router.registerMerchant(other);
        _create();
        vm.prank(other);
        router.createOrder(ORDER, address(usd), 1e6, uint64(block.timestamp + 1 hours));
        assertEq(router.getOrder(other, ORDER).amount, 1e6);
        assertEq(router.getOrder(merchant, ORDER).amount, PRICE);
    }

    function test_createOrder_revertsWhilePaused() public {
        vm.prank(owner);
        router.pause();
        vm.prank(merchant);
        vm.expectRevert(Admin.ContractPaused.selector);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1));
    }

    // --- cancelOrder -------------------------------------------------------------------------

    function test_cancelOrder_marksCancelled() public {
        _create();
        vm.prank(merchant);
        vm.expectEmit(true, true, false, false);
        emit OrderCancelled(merchant, ORDER);
        router.cancelOrder(ORDER);
        assertEq(
            uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Cancelled)
        );
    }

    function test_cancelOrder_keepsTheIdUsed() public {
        _create();
        vm.startPrank(merchant);
        router.cancelOrder(ORDER);
        vm.expectRevert(CheckoutRouter.OrderExists.selector);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1 hours));
        vm.stopPrank();
    }

    function test_cancelOrder_revertsForUnknownOrder() public {
        vm.prank(merchant);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.cancelOrder(ORDER);
    }

    function test_cancelOrder_onlyTheOwningMerchant() public {
        _create();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.None)
        );
        router.cancelOrder(ORDER);
    }

    function test_cancelOrder_cannotCancelTwice() public {
        _create();
        vm.startPrank(merchant);
        router.cancelOrder(ORDER);
        vm.expectRevert(
            abi.encodeWithSelector(
                CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Cancelled
            )
        );
        router.cancelOrder(ORDER);
        vm.stopPrank();
    }

    function test_orderKey_dependsOnMerchantAndId() public view {
        assertTrue(router.orderKey(merchant, ORDER) != router.orderKey(stranger, ORDER));
        assertTrue(
            router.orderKey(merchant, ORDER) != router.orderKey(merchant, bytes32(uint256(1)))
        );
    }
}
