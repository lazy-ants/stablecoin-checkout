// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CheckoutRouter} from "../../src/CheckoutRouter.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @dev Drives the router through random sequences of merchant, payer and owner actions and keeps
/// ghost totals that the invariant tests compare against the contract's own accounting.
contract EscrowHandler is Test {
    struct Ref {
        address merchant;
        bytes32 orderId;
    }

    CheckoutRouter public immutable router;
    MockERC20 public immutable usd;
    address public immutable owner;

    address[] public merchants;
    address[] public payouts;
    address[] public payers;
    Ref[] internal _refs;

    uint256 public paidIn;
    uint256 public refunded;
    uint256 public settled;
    uint256 public nextId;

    constructor(CheckoutRouter router_, MockERC20 usd_, address owner_) {
        router = router_;
        usd = usd_;
        owner = owner_;
        for (uint256 i = 0; i < 3; i++) {
            address m = address(uint160(0x1000 + i));
            address p = address(uint160(0x2000 + i));
            address buyer = address(uint160(0x3000 + i));
            vm.prank(m);
            router.registerMerchant(p);
            merchants.push(m);
            payouts.push(p);
            payers.push(buyer);
            vm.prank(buyer);
            usd.approve(address(router), type(uint256).max);
        }
    }

    function refCount() external view returns (uint256) {
        return _refs.length;
    }

    function refAt(uint256 i) external view returns (address, bytes32) {
        return (_refs[i].merchant, _refs[i].orderId);
    }

    function createOrder(uint256 merchantSeed, uint256 amount, uint256 ttl) external {
        address m = merchants[merchantSeed % merchants.length];
        amount = bound(amount, 1, 1_000_000e6);
        ttl = bound(ttl, 1, 3 days);
        bytes32 id = keccak256(abi.encode("order", nextId++));
        vm.prank(m);
        router.createOrder(id, address(usd), amount, uint64(block.timestamp + ttl));
        _refs.push(Ref(m, id));
    }

    function pay(uint256 orderSeed, uint256 payerSeed) external {
        if (_refs.length == 0) return;
        Ref memory r = _refs[orderSeed % _refs.length];
        CheckoutRouter.Order memory o = router.getOrder(r.merchant, r.orderId);
        if (o.status != CheckoutRouter.Status.Open || block.timestamp > o.expiresAt) return;
        address buyer = payers[payerSeed % payers.length];
        usd.mint(buyer, o.amount);
        vm.prank(buyer);
        router.pay(r.merchant, r.orderId, address(usd), o.amount);
        paidIn += o.amount;
    }

    function refund(uint256 orderSeed) external {
        if (_refs.length == 0) return;
        Ref memory r = _refs[orderSeed % _refs.length];
        CheckoutRouter.Order memory o = router.getOrder(r.merchant, r.orderId);
        if (o.status != CheckoutRouter.Status.Paid || block.timestamp >= o.settleAfter) return;
        vm.prank(r.merchant);
        router.refund(r.orderId);
        refunded += o.amount;
    }

    function settle(uint256 orderSeed, uint256 callerSeed) external {
        if (_refs.length == 0) return;
        Ref memory r = _refs[orderSeed % _refs.length];
        CheckoutRouter.Order memory o = router.getOrder(r.merchant, r.orderId);
        if (o.status != CheckoutRouter.Status.Paid || block.timestamp < o.settleAfter) return;
        vm.prank(address(uint160(0x9000 + (callerSeed % 5))));
        router.settle(r.merchant, r.orderId);
        settled += o.amount;
    }

    function cancel(uint256 orderSeed) external {
        if (_refs.length == 0) return;
        Ref memory r = _refs[orderSeed % _refs.length];
        vm.prank(r.merchant);
        router.cancelOrder(r.orderId);
    }

    function warp(uint256 delta) external {
        vm.warp(block.timestamp + bound(delta, 0, 2 days));
    }

    function setFee(uint256 bps) external {
        uint16 fee = uint16(bound(bps, 0, router.MAX_FEE_BPS()));
        vm.prank(owner);
        router.setFeeBps(fee);
    }

    function setWindow(uint256 window) external {
        vm.prank(owner);
        router.setRefundWindow(uint64(bound(window, 0, 3 days)));
    }

    function togglePause(uint256 seed) external {
        vm.startPrank(owner);
        if (router.paused()) router.unpause();
        else if (seed % 4 == 0) router.pause();
        vm.stopPrank();
    }
}
