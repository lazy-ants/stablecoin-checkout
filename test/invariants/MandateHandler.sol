// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CheckoutRouter} from "../../src/CheckoutRouter.sol";
import {AgentMandate} from "../../src/AgentMandate.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @dev One payer grants two agents a mandate for a single allowed merchant. Agents then try
/// random payments, including to a merchant that was never allowed, while time moves and the
/// payer revokes mandates. Successful payments are recorded so invariants can audit them.
contract MandateHandler is Test {
    uint256 public constant PER_PAYMENT = 100e6;
    uint256 public constant DAILY = 250e6;
    uint256 public constant INITIAL = 1_000_000e6;
    uint64 public immutable expiry;

    CheckoutRouter public immutable router;
    AgentMandate public immutable mandate;
    MockERC20 public immutable usd;

    address public immutable payer = address(0xBA7E);
    address public immutable allowedShop = address(0x5A);
    address public immutable otherShop = address(0x5B);
    address[2] public agents = [address(0xA1), address(0xA2)];
    bool[2] public revoked;

    uint256 public nextId;
    uint256 public totalSpentByAgents;
    uint256 public maxPaymentSeen;
    bool public paidToDisallowedMerchant;
    bool public paidAfterRevoke;
    bool public paidAfterExpiry;

    uint256[] internal _days;
    mapping(uint256 day => mapping(uint256 agentIndex => uint256)) public spentOnDay;
    mapping(uint256 day => bool) internal _daySeen;

    constructor(CheckoutRouter router_, AgentMandate mandate_, MockERC20 usd_) {
        router = router_;
        mandate = mandate_;
        usd = usd_;
        expiry = uint64(block.timestamp + 3 days);

        usd.mint(payer, INITIAL);
        vm.prank(payer);
        usd.approve(address(router), type(uint256).max);

        address[] memory shops = new address[](1);
        shops[0] = allowedShop;
        for (uint256 i = 0; i < 2; i++) {
            vm.prank(payer);
            mandate.grant(agents[i], address(usd), PER_PAYMENT, DAILY, expiry, shops);
        }
        vm.prank(allowedShop);
        router.registerMerchant(allowedShop);
        vm.prank(otherShop);
        router.registerMerchant(otherShop);
    }

    function dayCount() external view returns (uint256) {
        return _days.length;
    }

    function dayAt(uint256 i) external view returns (uint256) {
        return _days[i];
    }

    function agentPays(uint256 agentSeed, uint256 shopSeed, uint256 amount) external {
        uint256 idx = agentSeed % 2;
        address agent = agents[idx];
        address shop = shopSeed % 4 == 0 ? otherShop : allowedShop;
        amount = bound(amount, 1, PER_PAYMENT + 20e6); // sometimes above the per-payment cap

        bytes32 id = keccak256(abi.encode("order", nextId++));
        vm.prank(shop);
        router.createOrder(id, address(usd), amount, uint64(block.timestamp + 1 hours));

        vm.prank(agent);
        router.payAsAgent(payer, shop, id, address(usd), amount);

        // Reached only when the payment succeeded.
        if (shop == otherShop) paidToDisallowedMerchant = true;
        if (revoked[idx]) paidAfterRevoke = true;
        if (block.timestamp > expiry) paidAfterExpiry = true;
        totalSpentByAgents += amount;
        if (amount > maxPaymentSeen) maxPaymentSeen = amount;
        uint256 day = block.timestamp / 1 days;
        if (!_daySeen[day]) {
            _daySeen[day] = true;
            _days.push(day);
        }
        spentOnDay[day][idx] += amount;
    }

    function revokeAgent(uint256 agentSeed, uint256 chance) external {
        uint256 idx = agentSeed % 2;
        if (revoked[idx] || chance % 12 != 0) return; // revoking is rare, so payments keep flowing
        vm.prank(payer);
        mandate.revoke(agents[idx]);
        revoked[idx] = true;
    }

    function warp(uint256 delta) external {
        vm.warp(block.timestamp + bound(delta, 0, 3 hours));
    }
}
