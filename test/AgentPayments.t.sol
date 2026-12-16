// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RouterBase} from "./RouterBase.t.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {AgentMandate} from "../src/AgentMandate.sol";
import {Admin} from "../src/access/Admin.sol";
import {SafeTransfer} from "../src/libraries/SafeTransfer.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";

contract AgentPaymentsTest is RouterBase {
    AgentMandate internal mandate;
    address internal agent = address(0xA9E7);

    uint256 internal constant PER_PAYMENT = 300e6;
    uint256 internal constant DAILY = 500e6;

    event AgentPaid(address indexed agent, address indexed payer, bytes32 indexed orderKey);
    event MandateSet(address indexed mandate);

    function setUp() public override {
        super.setUp();
        mandate = new AgentMandate(address(router));
        vm.prank(owner);
        router.setMandate(address(mandate));
        vm.warp(10 days + 12 hours);
    }

    function _grant() internal {
        address[] memory shops = new address[](1);
        shops[0] = merchant;
        vm.prank(payer);
        mandate.grant(
            agent, address(usd), PER_PAYMENT, DAILY, uint64(block.timestamp + 7 days), shops
        );
    }

    function _agentPays(bytes32 id, uint256 amount) internal {
        vm.prank(agent);
        router.payAsAgent(payer, merchant, id, address(usd), amount);
    }

    // --- binding the registry ----------------------------------------------------------------

    function test_setMandate_storesTheRegistry() public view {
        assertEq(address(router.mandate()), address(mandate));
    }

    function test_setMandate_emits() public {
        CheckoutRouter fresh = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        AgentMandate m = new AgentMandate(address(fresh));
        vm.prank(owner);
        vm.expectEmit(true, false, false, false);
        emit MandateSet(address(m));
        fresh.setMandate(address(m));
    }

    function test_setMandate_onlyOwner() public {
        CheckoutRouter fresh = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        AgentMandate m = new AgentMandate(address(fresh));
        vm.prank(stranger);
        vm.expectRevert(Admin.NotOwner.selector);
        fresh.setMandate(address(m));
    }

    function test_setMandate_canOnlyBeSetOnce() public {
        AgentMandate other = new AgentMandate(address(router));
        vm.prank(owner);
        vm.expectRevert(CheckoutRouter.MandateAlreadySet.selector);
        router.setMandate(address(other));
    }

    function test_setMandate_revertsOnZero() public {
        CheckoutRouter fresh = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        vm.prank(owner);
        vm.expectRevert(Admin.ZeroAddress.selector);
        fresh.setMandate(address(0));
    }

    function test_setMandate_rejectsARegistryBoundToAnotherRouter() public {
        CheckoutRouter fresh = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        AgentMandate foreign = new AgentMandate(address(router));
        vm.prank(owner);
        vm.expectRevert(CheckoutRouter.MandateRouterMismatch.selector);
        fresh.setMandate(address(foreign));
    }

    function test_payAsAgent_revertsBeforeTheRegistryIsSet() public {
        CheckoutRouter fresh = new CheckoutRouter(owner, treasury, FEE_BPS, WINDOW);
        vm.prank(agent);
        vm.expectRevert(CheckoutRouter.MandateNotSet.selector);
        fresh.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }

    // --- paying within a mandate -------------------------------------------------------------

    function test_payAsAgent_paysFromThePayersBalance() public {
        _grant();
        _create();
        uint256 before = usd.balanceOf(payer);
        vm.expectEmit(true, true, true, false);
        emit AgentPaid(agent, payer, router.orderKey(merchant, ORDER));
        _agentPays(ORDER, PRICE);

        assertEq(usd.balanceOf(payer), before - PRICE);
        assertEq(usd.balanceOf(agent), 0, "the agent never holds the funds");
        assertEq(usd.balanceOf(address(router)), PRICE);
        CheckoutRouter.Order memory o = router.getOrder(merchant, ORDER);
        assertEq(o.payer, payer);
        assertEq(uint8(o.status), uint8(CheckoutRouter.Status.Paid));
        assertEq(mandate.getMandate(payer, agent).spentToday, PRICE);
    }

    function test_payAsAgent_orderGoesThroughTheNormalSettlement() public {
        _grant();
        _create();
        _agentPays(ORDER, PRICE);
        vm.warp(block.timestamp + WINDOW);
        router.settle(merchant, ORDER);
        assertEq(usd.balanceOf(treasury), (PRICE * FEE_BPS) / 10_000);
        assertEq(usd.balanceOf(payout), PRICE - (PRICE * FEE_BPS) / 10_000);
    }

    function test_payAsAgent_refundGoesToThePayerNotTheAgent() public {
        _grant();
        _create();
        _agentPays(ORDER, PRICE);
        uint256 before = usd.balanceOf(payer);
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(usd.balanceOf(payer), before + PRICE);
        assertEq(usd.balanceOf(agent), 0);
    }

    function test_payAsAgent_aRefundDoesNotRestoreTheDailyBudget() public {
        _grant();
        _create();
        _agentPays(ORDER, PRICE);
        vm.prank(merchant);
        router.refund(ORDER);
        assertEq(mandate.getMandate(payer, agent).spentToday, PRICE);
    }

    function test_payAsAgent_payerCanStillPayDirectly() public {
        _grant();
        _create();
        vm.prank(payer);
        router.pay(merchant, ORDER, address(usd), PRICE);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0, "direct payments use no mandate");
    }

    // --- limits and revocation ---------------------------------------------------------------

    function test_payAsAgent_revertsAbovePerPaymentCapAndChangesNothing() public {
        _grant();
        _create(ORDER, PER_PAYMENT + 1);
        vm.prank(agent);
        vm.expectRevert(AgentMandate.PerPaymentCapExceeded.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PER_PAYMENT + 1);
        assertEq(uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Open));
        assertEq(usd.balanceOf(address(router)), 0);
    }

    function test_payAsAgent_dailyCapAcrossSeveralOrders() public {
        _grant();
        _create(keccak256("a"), 250e6);
        _create(keccak256("b"), 250e6);
        _create(keccak256("c"), 100e6);
        _agentPays(keccak256("a"), 250e6);
        _agentPays(keccak256("b"), 250e6);
        vm.prank(agent);
        vm.expectRevert(AgentMandate.DailyCapExceeded.selector);
        router.payAsAgent(payer, merchant, keccak256("c"), address(usd), 100e6);
        assertEq(mandate.remainingToday(payer, agent), 0);
    }

    function test_payAsAgent_budgetRefreshesTheNextDay() public {
        _grant();
        _create(keccak256("a"), 250e6);
        _create(keccak256("b"), 250e6);
        _agentPays(keccak256("a"), 250e6);
        _agentPays(keccak256("b"), 250e6);
        vm.warp(block.timestamp + 1 days);
        _create(keccak256("c"), 100e6);
        _agentPays(keccak256("c"), 100e6);
        assertEq(mandate.getMandate(payer, agent).spentToday, 100e6);
    }

    function test_payAsAgent_revertsForAMerchantOutsideTheAllowlist() public {
        _grant();
        address other = address(0x0707);
        vm.prank(other);
        router.registerMerchant(other);
        vm.prank(other);
        router.createOrder(ORDER, address(usd), PRICE, uint64(block.timestamp + 1 hours));
        vm.prank(agent);
        vm.expectRevert(AgentMandate.MerchantNotAllowed.selector);
        router.payAsAgent(payer, other, ORDER, address(usd), PRICE);
    }

    function test_payAsAgent_revertsForAnotherToken() public {
        _grant();
        FeeOnTransferToken other = new FeeOnTransferToken();
        vm.prank(merchant);
        router.createOrder(ORDER, address(other), PRICE, uint64(block.timestamp + 1 hours));
        vm.prank(agent);
        vm.expectRevert(AgentMandate.TokenNotAllowed.selector);
        router.payAsAgent(payer, merchant, ORDER, address(other), PRICE);
    }

    function test_payAsAgent_revertsAfterTheMandateExpires() public {
        _grant();
        _create();
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(agent);
        vm.expectRevert(AgentMandate.Expired.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }

    function test_payAsAgent_revertsAfterRevocation() public {
        _grant();
        _create();
        vm.prank(payer);
        mandate.revoke(agent);
        vm.prank(agent);
        vm.expectRevert(AgentMandate.NotActive.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
        assertEq(usd.balanceOf(payer), 10_000e6);
    }

    function test_payAsAgent_revertsWithoutAnyMandate() public {
        _create();
        vm.prank(agent);
        vm.expectRevert(AgentMandate.NotActive.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }

    function test_payAsAgent_anotherAgentCannotUseTheMandate() public {
        _grant();
        _create();
        vm.prank(stranger);
        vm.expectRevert(AgentMandate.NotActive.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }

    function test_payAsAgent_cannotSpendFromAPayerWhoNeverGrantedAMandate() public {
        _grant();
        address victim = address(0x71C7);
        usd.mint(victim, 1_000e6);
        vm.prank(victim);
        usd.approve(address(router), type(uint256).max);
        _create();
        vm.prank(agent);
        vm.expectRevert(AgentMandate.NotActive.selector);
        router.payAsAgent(victim, merchant, ORDER, address(usd), PRICE);
        assertEq(usd.balanceOf(victim), 1_000e6);
    }

    // --- failures roll everything back -------------------------------------------------------

    function test_payAsAgent_wrongAmountRollsBackTheMandateSpend() public {
        _grant();
        _create();
        vm.prank(agent);
        vm.expectRevert(CheckoutRouter.AmountMismatch.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE - 1);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0);
    }

    function test_payAsAgent_missingApprovalRollsBackTheMandateSpend() public {
        _grant();
        _create();
        vm.prank(payer);
        usd.approve(address(router), 0);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(SafeTransfer.TransferFailed.selector, address(usd)));
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0);
        assertEq(uint8(router.getOrder(merchant, ORDER).status), uint8(CheckoutRouter.Status.Open));
    }

    function test_payAsAgent_expiredOrderRollsBackTheMandateSpend() public {
        _grant();
        _create();
        vm.warp(block.timestamp + 2 hours);
        vm.prank(agent);
        vm.expectRevert(CheckoutRouter.OrderExpired.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0);
    }

    function test_payAsAgent_cannotPayTheSameOrderTwice() public {
        _grant();
        _create();
        _agentPays(ORDER, PRICE);
        vm.prank(agent);
        vm.expectRevert(
            abi.encodeWithSelector(CheckoutRouter.OrderNotOpen.selector, CheckoutRouter.Status.Paid)
        );
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
        assertEq(mandate.getMandate(payer, agent).spentToday, PRICE);
    }

    function test_payAsAgent_revertsWhilePaused() public {
        _grant();
        _create();
        vm.prank(owner);
        router.pause();
        vm.prank(agent);
        vm.expectRevert(Admin.ContractPaused.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }

    function test_mandate_cannotBeConsumedDirectlyByTheAgent() public {
        _grant();
        vm.prank(agent);
        vm.expectRevert(AgentMandate.NotRouter.selector);
        mandate.consume(payer, agent, merchant, address(usd), PRICE);
    }

    function test_payAsAgent_aReplacedMandateAppliesImmediately() public {
        _grant();
        _create();
        address[] memory shops = new address[](1);
        shops[0] = merchant;
        vm.prank(payer);
        mandate.grant(agent, address(usd), 100e6, 100e6, uint64(block.timestamp + 1 days), shops);
        vm.prank(agent);
        vm.expectRevert(AgentMandate.PerPaymentCapExceeded.selector);
        router.payAsAgent(payer, merchant, ORDER, address(usd), PRICE);
    }
}
