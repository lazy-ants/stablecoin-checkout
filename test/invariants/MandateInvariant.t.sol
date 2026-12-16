// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {CheckoutRouter} from "../../src/CheckoutRouter.sol";
import {AgentMandate} from "../../src/AgentMandate.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MandateHandler} from "./MandateHandler.sol";

contract MandateInvariantTest is Test {
    CheckoutRouter internal router;
    AgentMandate internal mandate;
    MockERC20 internal usd;
    MandateHandler internal handler;

    function setUp() public {
        vm.warp(10 days);
        usd = new MockERC20();
        router = new CheckoutRouter(address(0xA0), address(0x7EA5), 100, 1 days);
        mandate = new AgentMandate(address(router));
        vm.prank(address(0xA0));
        router.setMandate(address(mandate));
        handler = new MandateHandler(router, mandate, usd);
        targetContract(address(handler));
    }

    /// An agent never moves more than the daily cap inside one UTC day.
    function invariant_noAgentExceedsTheDailyCap() public view {
        uint256 n = handler.dayCount();
        for (uint256 i = 0; i < n; i++) {
            uint256 day = handler.dayAt(i);
            assertLe(handler.spentOnDay(day, 0), handler.DAILY());
            assertLe(handler.spentOnDay(day, 1), handler.DAILY());
        }
    }

    /// No single payment is above the per-payment cap.
    function invariant_noPaymentExceedsThePerPaymentCap() public view {
        assertLe(handler.maxPaymentSeen(), handler.PER_PAYMENT());
    }

    /// Agents only ever reach merchants the payer allowed.
    function invariant_agentsNeverPayAnUnlistedMerchant() public view {
        assertFalse(handler.paidToDisallowedMerchant());
    }

    /// A revoked mandate can never be used again.
    function invariant_revocationIsFinal() public view {
        assertFalse(handler.paidAfterRevoke());
    }

    /// An expired mandate can never be used.
    function invariant_expiryIsFinal() public view {
        assertFalse(handler.paidAfterExpiry());
    }

    /// The payer's balance falls by exactly what the agents spent, and the router holds it.
    function invariant_payerLosesOnlyWhatAgentsSpent() public view {
        assertEq(usd.balanceOf(handler.payer()), handler.INITIAL() - handler.totalSpentByAgents());
        assertEq(usd.balanceOf(address(router)), handler.totalSpentByAgents());
        assertEq(router.totalEscrowed(address(usd)), handler.totalSpentByAgents());
    }
}
