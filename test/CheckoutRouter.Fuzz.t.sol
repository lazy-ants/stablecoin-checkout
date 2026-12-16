// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";

contract CheckoutRouterFuzzTest is RouterBase {
    // --- the split ---------------------------------------------------------------------------

    function testFuzz_splitAmount_partsAlwaysSumToTheAmount(uint128 amount, uint16 bps)
        public
        view
    {
        bps = uint16(bound(bps, 0, router.MAX_FEE_BPS()));
        (uint256 fee, uint256 net) = router.splitAmount(amount, bps);
        assertEq(fee + net, amount);
    }

    function testFuzz_splitAmount_feeNeverExceedsTheConfiguredShare(uint128 amount, uint16 bps)
        public
        view
    {
        bps = uint16(bound(bps, 0, router.MAX_FEE_BPS()));
        (uint256 fee,) = router.splitAmount(amount, bps);
        assertLe(fee * 10_000, uint256(amount) * bps);
        assertLe(fee, amount);
    }

    function testFuzz_splitAmount_roundingLosesLessThanOneUnit(uint128 amount, uint16 bps)
        public
        view
    {
        bps = uint16(bound(bps, 0, router.MAX_FEE_BPS()));
        (uint256 fee,) = router.splitAmount(amount, bps);
        // The exact fee is amount * bps / 10_000; the stored fee is that value rounded down.
        uint256 exactTimes10k = uint256(amount) * bps;
        assertGt((fee + 1) * 10_000, exactTimes10k);
    }

    function testFuzz_splitAmount_feeGrowsWithTheRate(uint128 amount, uint16 a, uint16 b)
        public
        view
    {
        a = uint16(bound(a, 0, router.MAX_FEE_BPS()));
        b = uint16(bound(b, a, router.MAX_FEE_BPS()));
        (uint256 feeA,) = router.splitAmount(amount, a);
        (uint256 feeB,) = router.splitAmount(amount, b);
        assertLe(feeA, feeB);
    }

    function testFuzz_splitAmount_zeroRateTakesNothing(uint128 amount) public view {
        (uint256 fee, uint256 net) = router.splitAmount(amount, 0);
        assertEq(fee, 0);
        assertEq(net, amount);
    }

    // --- whole flows -------------------------------------------------------------------------

    function testFuzz_settle_distributesExactlyTheEscrow(uint128 amount, uint16 bps, uint64 window)
        public
    {
        amount = uint128(bound(amount, 1, 1_000_000_000e6));
        bps = uint16(bound(bps, 0, router.MAX_FEE_BPS()));
        window = uint64(bound(window, 0, router.MAX_REFUND_WINDOW()));
        vm.startPrank(owner);
        router.setFeeBps(bps);
        router.setRefundWindow(window);
        vm.stopPrank();

        usd.mint(payer, amount);
        _create(ORDER, amount);
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), amount);

        vm.warp(block.timestamp + window);
        router.settle(merchant, ORDER);

        assertEq(usd.balanceOf(payout) + usd.balanceOf(treasury), amount);
        assertEq(usd.balanceOf(address(router)), 0);
        assertEq(router.totalEscrowed(address(usd)), 0);
        (uint256 fee,) = router.splitAmount(amount, bps);
        assertEq(usd.balanceOf(treasury), fee);
    }

    function testFuzz_refund_returnsExactlyWhatWasPaid(uint128 amount, uint64 elapsed) public {
        amount = uint128(bound(amount, 1, 1_000_000_000e6));
        elapsed = uint64(bound(elapsed, 0, WINDOW - 1));
        usd.mint(payer, amount);
        uint256 before = usd.balanceOf(payer);
        _create(ORDER, amount);
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), amount);

        vm.warp(block.timestamp + elapsed);
        vm.prank(merchant);
        router.refund(ORDER);

        assertEq(usd.balanceOf(payer), before);
        assertEq(usd.balanceOf(address(router)), 0);
    }

    function testFuzz_refund_isImpossibleOnceTheWindowHasClosed(uint64 extra) public {
        extra = uint64(bound(extra, 0, 365 days));
        _create();
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
        vm.warp(block.timestamp + WINDOW + extra);
        vm.prank(merchant);
        vm.expectRevert(CheckoutRouter.RefundWindowClosed.selector);
        router.refund(ORDER);
    }

    function testFuzz_settle_isImpossibleBeforeTheWindowCloses(uint64 elapsed) public {
        elapsed = uint64(bound(elapsed, 0, WINDOW - 1));
        _create();
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
        vm.warp(block.timestamp + elapsed);
        vm.expectRevert(CheckoutRouter.RefundWindowOpen.selector);
        router.settle(merchant, ORDER);
    }

    function testFuzz_pay_onlyTheExactAmountSucceeds(uint128 price, uint128 attempt) public {
        price = uint128(bound(price, 1, 1_000_000e6));
        vm.assume(attempt != price);
        usd.mint(payer, uint256(price) + attempt);
        _create(ORDER, price);

        vm.prank(payer);
        vm.expectRevert(CheckoutRouter.AmountMismatch.selector);
        router.pay(merchant, ORDER, address(usd), attempt);

        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), price);
        assertEq(usd.balanceOf(address(router)), price);
    }

    function testFuzz_pay_expiryBoundaryIsInclusive(uint64 ttl, uint64 elapsed) public {
        ttl = uint64(bound(ttl, 1, 30 days));
        elapsed = uint64(bound(elapsed, 0, 60 days));
        vm.prank(merchant);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp) + ttl);
        vm.warp(block.timestamp + elapsed);

        vm.prank(payer);
        if (elapsed > ttl) vm.expectRevert(CheckoutRouter.OrderExpired.selector);
        router.pay(merchant, ORDER, address(usd), PRICE);
    }

    function testFuzz_orderIds_areIndependentAcrossMerchants(bytes32 id, address otherMerchant)
        public
    {
        vm.assume(id != bytes32(0));
        vm.assume(otherMerchant != address(0) && otherMerchant != merchant);
        vm.prank(otherMerchant);
        router.registerMerchant(otherMerchant);

        vm.prank(merchant);
        router.createOrder(id, address(usd), 1e6, uint64(block.timestamp + 1));
        vm.prank(otherMerchant);
        router.createOrder(id, address(usd), 2e6, uint64(block.timestamp + 1));

        assertEq(router.getOrder(merchant, id).amount, 1e6);
        assertEq(router.getOrder(otherMerchant, id).amount, 2e6);
    }

    function testFuzz_escrowTracksTheSumOfPaidOrders(uint8 count) public {
        count = uint8(bound(count, 1, 12));
        uint256 expected;
        for (uint256 i = 0; i < count; i++) {
            uint256 amount = (i + 1) * 3e6;
            usd.mint(payer, amount);
            bytes32 id = keccak256(abi.encode("order", i));
            _create(id, amount);
            vm.prank(payer);
            router.pay(merchant, id, address(usd), amount);
            expected += amount;
        }
        assertEq(router.totalEscrowed(address(usd)), expected);
        assertEq(usd.balanceOf(address(router)), expected);
    }
}
