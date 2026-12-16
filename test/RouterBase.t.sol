// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @dev Shared fixture: a router with a 1% fee and a one day refund window, a merchant and a payer.
abstract contract RouterBase is Test {
    CheckoutRouter internal router;
    MockERC20 internal usd;

    address internal owner = address(0xA0);
    address internal treasury = address(0x7EA5);
    address internal merchant = address(0x3E7C);
    address internal payout = address(0x9A70);
    address internal payer = address(0xBA7E);
    address internal stranger = address(0xBAD);

    uint16 internal constant FEE_BPS = 100;
    uint64 internal constant WINDOW = 1 days;
    bytes32 internal constant ORDER = keccak256("order-1");
    uint256 internal constant PRICE = 250e6;

    function setUp() public virtual {
        usd = new MockERC20();
        router = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        vm.prank(merchant);
        router.registerMerchant(payout);
        usd.mint(payer, 10_000e6);
        vm.prank(payer);
        usd.approve(address(router), type(uint256).max);
    }

    function _create(bytes32 id, uint256 amount) internal {
        vm.prank(merchant);
        router.createOrder(id, address(usd), amount, uint64(block.timestamp + 1 hours));
    }

    function _create() internal {
        _create(ORDER, PRICE);
    }
}
