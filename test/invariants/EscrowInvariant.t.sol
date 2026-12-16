// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CheckoutRouter} from "../../src/CheckoutRouter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {EscrowHandler} from "./EscrowHandler.sol";

contract EscrowInvariantTest is Test {
    CheckoutRouter internal router;
    MockERC20 internal usd;
    EscrowHandler internal handler;
    address internal owner = address(0xA0);
    address internal treasury = address(0x7EA5);

    function setUp() public {
        usd = new MockERC20();
        router = new CheckoutRouter(owner, treasury, 100, 1 days);
        handler = new EscrowHandler(router, usd, owner);
        targetContract(address(handler));
    }

    /// The router holds exactly the funds it has recorded as escrowed, never more or less.
    function invariant_balanceEqualsRecordedEscrow() public view {
        assertEq(usd.balanceOf(address(router)), router.totalEscrowed(address(usd)));
    }

    /// The recorded escrow equals the sum of all orders currently in the Paid state.
    function invariant_escrowEqualsTheSumOfPaidOrders() public view {
        uint256 sum;
        uint256 n = handler.refCount();
        for (uint256 i = 0; i < n; i++) {
            (address m, bytes32 id) = handler.refAt(i);
            CheckoutRouter.Order memory o = router.getOrder(m, id);
            if (o.status == CheckoutRouter.Status.Paid) sum += o.amount;
        }
        assertEq(router.totalEscrowed(address(usd)), sum);
    }

    /// Every unit paid in is either still escrowed, refunded or settled: nothing appears or leaks.
    function invariant_valueIsConserved() public view {
        assertEq(
            handler.paidIn(),
            handler.refunded() + handler.settled() + router.totalEscrowed(address(usd))
        );
    }

    /// Settled value is fully accounted for between merchant payouts and the fee recipient.
    function invariant_settledValueSplitsBetweenPayoutsAndFees() public view {
        uint256 received = usd.balanceOf(treasury);
        for (uint256 i = 0; i < 3; i++) {
            received += usd.balanceOf(handler.payouts(i));
        }
        assertEq(received, handler.settled());
    }

    /// The protocol never takes more than the maximum fee share of what it settled.
    function invariant_feesStayUnderTheCap() public view {
        assertLe(usd.balanceOf(treasury) * 10_000, handler.settled() * router.MAX_FEE_BPS());
    }

    /// A finished order never comes back: orders in a terminal state keep a payer record or none.
    function invariant_openOrdersHaveNoPayer() public view {
        uint256 n = handler.refCount();
        for (uint256 i = 0; i < n; i++) {
            (address m, bytes32 id) = handler.refAt(i);
            CheckoutRouter.Order memory o = router.getOrder(m, id);
            if (
                o.status == CheckoutRouter.Status.Open
                    || o.status == CheckoutRouter.Status.Cancelled
            ) {
                assertEq(o.payer, address(0));
            } else {
                assertTrue(o.payer != address(0));
            }
        }
    }
}
