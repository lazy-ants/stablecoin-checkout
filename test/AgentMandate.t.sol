// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {AgentMandate} from "../src/AgentMandate.sol";

/// @dev The test contract plays the router, the only address allowed to record spends.
contract AgentMandateTest is Test {
    AgentMandate internal mandate;

    address internal payer = address(0xBA7E);
    address internal agent = address(0xA9E7);
    address internal shopA = address(0x5A);
    address internal shopB = address(0x5B);
    address internal token = address(0x70CE);
    address internal stranger = address(0xBAD);

    uint256 internal constant PER_PAYMENT = 100e6;
    uint256 internal constant DAILY = 250e6;

    event MandateGranted(
        address indexed payer,
        address indexed agent,
        address token,
        uint256 perPaymentCap,
        uint256 dailyCap,
        uint64 expiry,
        uint32 nonce
    );
    event MandateRevoked(address indexed payer, address indexed agent);
    event MerchantAllowanceSet(
        address indexed payer, address indexed agent, address indexed merchant, bool allowed
    );
    event MandateConsumed(
        address indexed payer,
        address indexed agent,
        address indexed merchant,
        uint256 amount,
        uint256 spentToday
    );

    function setUp() public {
        vm.warp(10 days + 12 hours); // mid-day, so tests do not sit on a day boundary
        mandate = new AgentMandate(address(this));
    }

    function _merchants() internal view returns (address[] memory list) {
        list = new address[](1);
        list[0] = shopA;
    }

    function _grant() internal {
        vm.prank(payer);
        mandate.grant(
            agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 7 days), _merchants()
        );
    }

    // --- constructor -------------------------------------------------------------------------

    function test_constructor_bindsTheRouter() public view {
        assertEq(mandate.router(), address(this));
    }

    function test_constructor_revertsOnZeroRouter() public {
        vm.expectRevert(AgentMandate.ZeroAddress.selector);
        new AgentMandate(address(0));
    }

    // --- grant -------------------------------------------------------------------------------

    function test_grant_storesTheMandate() public {
        uint64 expiry = uint64(block.timestamp + 7 days);
        vm.prank(payer);
        vm.expectEmit(true, true, false, true);
        emit MandateGranted(payer, agent, token, PER_PAYMENT, DAILY, expiry, 1);
        mandate.grant(agent, token, PER_PAYMENT, DAILY, expiry, _merchants());

        AgentMandate.Mandate memory m = mandate.getMandate(payer, agent);
        assertEq(m.token, token);
        assertEq(m.perPaymentCap, PER_PAYMENT);
        assertEq(m.dailyCap, DAILY);
        assertEq(m.expiry, expiry);
        assertTrue(m.active);
        assertEq(m.nonce, 1);
        assertEq(m.spentToday, 0);
        assertTrue(mandate.isMerchantAllowed(payer, agent, shopA));
        assertFalse(mandate.isMerchantAllowed(payer, agent, shopB));
    }

    function test_grant_revertsOnZeroAgentOrToken() public {
        vm.startPrank(payer);
        vm.expectRevert(AgentMandate.ZeroAddress.selector);
        mandate.grant(
            address(0), token, PER_PAYMENT, DAILY, uint64(block.timestamp + 1), _merchants()
        );
        vm.expectRevert(AgentMandate.ZeroAddress.selector);
        mandate.grant(
            agent, address(0), PER_PAYMENT, DAILY, uint64(block.timestamp + 1), _merchants()
        );
        vm.stopPrank();
    }

    function test_grant_payerCannotBeItsOwnAgent() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(payer, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 1), _merchants());
    }

    function test_grant_revertsOnZeroPerPaymentCap() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(agent, token, 0, DAILY, uint64(block.timestamp + 1), _merchants());
    }

    function test_grant_revertsWhenPerPaymentCapExceedsDailyCap() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(agent, token, DAILY + 1, DAILY, uint64(block.timestamp + 1), _merchants());
    }

    function test_grant_revertsWhenDailyCapDoesNotFitUint128() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(
            agent,
            token,
            1,
            uint256(type(uint128).max) + 1,
            uint64(block.timestamp + 1),
            _merchants()
        );
    }

    function test_grant_revertsWhenAlreadyExpired() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp), _merchants());
    }

    function test_grant_requiresAtLeastOneMerchant() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(
            agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 1), new address[](0)
        );
    }

    function test_grant_limitsTheMerchantListLength() public {
        address[] memory many = new address[](51);
        for (uint256 i = 0; i < many.length; i++) {
            many[i] = address(uint160(0x1000 + i));
        }
        vm.prank(payer);
        vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 1), many);
    }

    function test_grant_revertsOnAZeroMerchant() public {
        address[] memory list = new address[](1);
        vm.prank(payer);
        vm.expectRevert(AgentMandate.ZeroAddress.selector);
        mandate.grant(agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 1), list);
    }

    function test_grant_replacingStartsAFreshAllowlistAndSpend() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 60e6);

        address[] memory onlyB = new address[](1);
        onlyB[0] = shopB;
        vm.prank(payer);
        mandate.grant(agent, token, PER_PAYMENT, DAILY, uint64(block.timestamp + 7 days), onlyB);

        assertEq(mandate.getMandate(payer, agent).nonce, 2);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0);
        assertFalse(mandate.isMerchantAllowed(payer, agent, shopA), "old allowlist is gone");
        assertTrue(mandate.isMerchantAllowed(payer, agent, shopB));
    }

    function test_grant_isScopedPerPayerAndAgent() public {
        _grant();
        assertFalse(mandate.getMandate(stranger, agent).active);
        assertFalse(mandate.getMandate(payer, stranger).active);
    }

    // --- merchants ---------------------------------------------------------------------------

    function test_setMerchantAllowed_addsAndRemoves() public {
        _grant();
        vm.prank(payer);
        vm.expectEmit(true, true, true, true);
        emit MerchantAllowanceSet(payer, agent, shopB, true);
        mandate.setMerchantAllowed(agent, shopB, true);
        assertTrue(mandate.isMerchantAllowed(payer, agent, shopB));

        vm.prank(payer);
        mandate.setMerchantAllowed(agent, shopA, false);
        assertFalse(mandate.isMerchantAllowed(payer, agent, shopA));
    }

    function test_setMerchantAllowed_revertsWithoutAMandate() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.NoMandate.selector);
        mandate.setMerchantAllowed(agent, shopA, true);
    }

    function test_setMerchantAllowed_revertsOnZeroMerchant() public {
        _grant();
        vm.prank(payer);
        vm.expectRevert(AgentMandate.ZeroAddress.selector);
        mandate.setMerchantAllowed(agent, address(0), true);
    }

    function test_setMerchantAllowed_agentCannotEditItsOwnAllowlist() public {
        _grant();
        vm.prank(agent);
        vm.expectRevert(AgentMandate.NoMandate.selector);
        mandate.setMerchantAllowed(agent, shopB, true);
        assertFalse(mandate.isMerchantAllowed(payer, agent, shopB));
    }

    // --- consume: access and basic limits ----------------------------------------------------

    function test_consume_onlyTheRouter() public {
        _grant();
        vm.prank(stranger);
        vm.expectRevert(AgentMandate.NotRouter.selector);
        mandate.consume(payer, agent, shopA, token, 1);
    }

    function test_consume_recordsTheSpend() public {
        _grant();
        vm.expectEmit(true, true, true, true);
        emit MandateConsumed(payer, agent, shopA, 40e6, 40e6);
        mandate.consume(payer, agent, shopA, token, 40e6);
        mandate.consume(payer, agent, shopA, token, 60e6);
        assertEq(mandate.getMandate(payer, agent).spentToday, 100e6);
        assertEq(mandate.remainingToday(payer, agent), DAILY - 100e6);
    }

    function test_consume_revertsWithoutAMandate() public {
        vm.expectRevert(AgentMandate.NotActive.selector);
        mandate.consume(payer, agent, shopA, token, 1);
    }

    function test_consume_revertsForTheWrongToken() public {
        _grant();
        vm.expectRevert(AgentMandate.TokenNotAllowed.selector);
        mandate.consume(payer, agent, shopA, address(0xDEAD), 1);
    }

    function test_consume_revertsForAMerchantOutsideTheAllowlist() public {
        _grant();
        vm.expectRevert(AgentMandate.MerchantNotAllowed.selector);
        mandate.consume(payer, agent, shopB, token, 1);
    }

    function test_consume_revertsAbovePerPaymentCap() public {
        _grant();
        vm.expectRevert(AgentMandate.PerPaymentCapExceeded.selector);
        mandate.consume(payer, agent, shopA, token, PER_PAYMENT + 1);
    }

    function test_consume_allowsExactlyThePerPaymentCap() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, PER_PAYMENT);
        assertEq(mandate.getMandate(payer, agent).spentToday, PER_PAYMENT);
    }

    function test_consume_zeroAmountIsHarmless() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 0);
        assertEq(mandate.getMandate(payer, agent).spentToday, 0);
    }

    // --- consume: daily window ---------------------------------------------------------------

    function test_consume_revertsWhenTheDailyCapWouldBeExceeded() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 100e6);
        vm.expectRevert(AgentMandate.DailyCapExceeded.selector);
        mandate.consume(payer, agent, shopA, token, 51e6);
    }

    function test_consume_allowsExactlyTheDailyCap() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 50e6);
        assertEq(mandate.remainingToday(payer, agent), 0);
    }

    function test_consume_dailyWindowResetsOnTheNextDay() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 50e6);

        vm.warp(block.timestamp + 1 days);
        mandate.consume(payer, agent, shopA, token, 100e6);
        assertEq(mandate.getMandate(payer, agent).spentToday, 100e6);
    }

    function test_consume_dayBoundaryIsUtcMidnight() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 100e6);
        mandate.consume(payer, agent, shopA, token, 100e6);
        uint256 midnight = ((block.timestamp / 1 days) + 1) * 1 days;
        vm.warp(midnight - 1);
        vm.expectRevert(AgentMandate.DailyCapExceeded.selector);
        mandate.consume(payer, agent, shopA, token, 100e6);
        vm.warp(midnight);
        mandate.consume(payer, agent, shopA, token, 100e6);
    }

    function test_remainingToday_reflectsTheDayRollover() public {
        _grant();
        mandate.consume(payer, agent, shopA, token, 100e6);
        assertEq(mandate.remainingToday(payer, agent), 150e6);
        vm.warp(block.timestamp + 1 days);
        assertEq(mandate.remainingToday(payer, agent), DAILY);
    }

    // --- expiry and revocation ---------------------------------------------------------------

    function test_consume_worksAtTheExpiryTimestamp() public {
        _grant();
        vm.warp(block.timestamp + 7 days);
        mandate.consume(payer, agent, shopA, token, 1);
    }

    function test_consume_revertsAfterExpiry() public {
        _grant();
        vm.warp(block.timestamp + 7 days + 1);
        vm.expectRevert(AgentMandate.Expired.selector);
        mandate.consume(payer, agent, shopA, token, 1);
    }

    function test_remainingToday_isZeroAfterExpiry() public {
        _grant();
        vm.warp(block.timestamp + 7 days + 1);
        assertEq(mandate.remainingToday(payer, agent), 0);
    }

    function test_revoke_stopsFurtherSpending() public {
        _grant();
        vm.prank(payer);
        vm.expectEmit(true, true, false, false);
        emit MandateRevoked(payer, agent);
        mandate.revoke(agent);
        assertFalse(mandate.getMandate(payer, agent).active);
        assertEq(mandate.remainingToday(payer, agent), 0);
        vm.expectRevert(AgentMandate.NotActive.selector);
        mandate.consume(payer, agent, shopA, token, 1);
    }

    function test_revoke_revertsWithoutAnActiveMandate() public {
        vm.prank(payer);
        vm.expectRevert(AgentMandate.NotActive.selector);
        mandate.revoke(agent);
    }

    function test_revoke_cannotRevokeTwice() public {
        _grant();
        vm.startPrank(payer);
        mandate.revoke(agent);
        vm.expectRevert(AgentMandate.NotActive.selector);
        mandate.revoke(agent);
        vm.stopPrank();
    }

    function test_revoke_onlyTheGrantingPayerCanRevoke() public {
        _grant();
        vm.prank(stranger);
        vm.expectRevert(AgentMandate.NotActive.selector);
        mandate.revoke(agent);
        assertTrue(mandate.getMandate(payer, agent).active);
    }

    function test_revoke_canBeFollowedByANewGrant() public {
        _grant();
        vm.prank(payer);
        mandate.revoke(agent);
        _grant();
        mandate.consume(payer, agent, shopA, token, 1);
        assertEq(mandate.getMandate(payer, agent).nonce, 2);
    }

    // --- fuzz --------------------------------------------------------------------------------

    function testFuzz_consume_neverExceedsTheDailyCap(uint8 steps, uint128 seed) public {
        steps = uint8(bound(steps, 1, 30));
        _grant();
        uint256 spent;
        for (uint256 i = 0; i < steps; i++) {
            uint256 amount = uint256(keccak256(abi.encode(seed, i))) % (PER_PAYMENT + 1);
            if (spent + amount > DAILY) {
                vm.expectRevert(AgentMandate.DailyCapExceeded.selector);
                mandate.consume(payer, agent, shopA, token, amount);
            } else {
                mandate.consume(payer, agent, shopA, token, amount);
                spent += amount;
            }
        }
        assertEq(mandate.getMandate(payer, agent).spentToday, spent);
        assertLe(spent, DAILY);
    }

    function testFuzz_grant_acceptsOnlyCoherentLimits(uint128 perPayment, uint128 daily) public {
        bool valid = perPayment != 0 && perPayment <= daily;
        vm.prank(payer);
        if (!valid) vm.expectRevert(AgentMandate.InvalidMandate.selector);
        mandate.grant(
            agent, token, perPayment, daily, uint64(block.timestamp + 1 days), _merchants()
        );
    }
}
