// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAgentMandate} from "./interfaces/IAgentMandate.sol";

/// @notice Spending mandates that let an automated agent pay merchants on a payer's behalf, within
/// limits the payer sets and can withdraw at any time. The mandate does not hold funds: the payer
/// keeps their tokens and approves the router, and the router asks this contract for permission
/// before it pulls anything.
/// @dev NOT AUDITED. See SECURITY.md for the trust assumptions and known limitations.
contract AgentMandate is IAgentMandate {
    struct Mandate {
        address token;
        uint128 perPaymentCap;
        uint128 dailyCap;
        uint64 expiry;
        bool active;
        uint32 nonce;
        uint64 day;
        uint128 spentToday;
    }

    uint256 public constant MAX_MERCHANTS = 50;

    /// @notice The only address allowed to record spends.
    address public immutable router;

    mapping(address payer => mapping(address agent => Mandate)) private _mandates;
    mapping(bytes32 key => bool) private _allowed;

    error ZeroAddress();
    error NotRouter();
    error InvalidMandate();
    error NoMandate();
    error NotActive();
    error Expired();
    error TokenNotAllowed();
    error MerchantNotAllowed();
    error PerPaymentCapExceeded();
    error DailyCapExceeded();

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

    constructor(address router_) {
        if (router_ == address(0)) revert ZeroAddress();
        router = router_;
    }

    /// @notice Grants (or replaces) the caller's mandate for `agent`. A new grant starts with a
    /// fresh merchant allowlist and a zero daily spend.
    function grant(
        address agent,
        address token,
        uint256 perPaymentCap,
        uint256 dailyCap,
        uint64 expiry,
        address[] calldata merchants
    ) external {
        if (agent == address(0) || token == address(0)) revert ZeroAddress();
        if (agent == msg.sender) revert InvalidMandate();
        if (perPaymentCap == 0 || perPaymentCap > dailyCap || dailyCap > type(uint128).max) {
            revert InvalidMandate();
        }
        if (expiry <= block.timestamp) revert InvalidMandate();
        if (merchants.length == 0 || merchants.length > MAX_MERCHANTS) revert InvalidMandate();

        Mandate storage m = _mandates[msg.sender][agent];
        uint32 nonce = m.nonce + 1;
        _mandates[msg.sender][agent] = Mandate({
            token: token,
            perPaymentCap: uint128(perPaymentCap),
            dailyCap: uint128(dailyCap),
            expiry: expiry,
            active: true,
            nonce: nonce,
            day: 0,
            spentToday: 0
        });

        for (uint256 i = 0; i < merchants.length; i++) {
            if (merchants[i] == address(0)) revert ZeroAddress();
            _allowed[_key(msg.sender, agent, nonce, merchants[i])] = true;
            emit MerchantAllowanceSet(msg.sender, agent, merchants[i], true);
        }
        emit MandateGranted(msg.sender, agent, token, perPaymentCap, dailyCap, expiry, nonce);
    }

    /// @notice Adds or removes a merchant on the caller's current mandate for `agent`.
    function setMerchantAllowed(address agent, address merchant, bool allowed) external {
        Mandate storage m = _mandates[msg.sender][agent];
        if (m.nonce == 0) revert NoMandate();
        if (merchant == address(0)) revert ZeroAddress();
        _allowed[_key(msg.sender, agent, m.nonce, merchant)] = allowed;
        emit MerchantAllowanceSet(msg.sender, agent, merchant, allowed);
    }

    /// @notice Withdraws the caller's mandate for `agent` immediately.
    function revoke(address agent) external {
        Mandate storage m = _mandates[msg.sender][agent];
        if (!m.active) revert NotActive();
        m.active = false;
        emit MandateRevoked(msg.sender, agent);
    }

    /// @inheritdoc IAgentMandate
    function consume(address payer, address agent, address merchant, address token, uint256 amount)
        external
    {
        if (msg.sender != router) revert NotRouter();
        Mandate storage m = _mandates[payer][agent];
        if (!m.active) revert NotActive();
        if (block.timestamp > m.expiry) revert Expired();
        if (token != m.token) revert TokenNotAllowed();
        if (!_allowed[_key(payer, agent, m.nonce, merchant)]) revert MerchantNotAllowed();
        if (amount > m.perPaymentCap) revert PerPaymentCapExceeded();

        uint64 today = uint64(block.timestamp / 1 days);
        if (m.day != today) {
            m.day = today;
            m.spentToday = 0;
        }
        uint256 newSpent = uint256(m.spentToday) + amount;
        if (newSpent > m.dailyCap) revert DailyCapExceeded();
        m.spentToday = uint128(newSpent);
        emit MandateConsumed(payer, agent, merchant, amount, newSpent);
    }

    // -------------------------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------------------------

    function getMandate(address payer, address agent) external view returns (Mandate memory) {
        return _mandates[payer][agent];
    }

    function isMerchantAllowed(address payer, address agent, address merchant)
        external
        view
        returns (bool)
    {
        return _allowed[_key(payer, agent, _mandates[payer][agent].nonce, merchant)];
    }

    /// @notice What the agent could still spend today. Zero when the mandate is inactive or expired.
    function remainingToday(address payer, address agent) external view returns (uint256) {
        Mandate storage m = _mandates[payer][agent];
        if (!m.active || block.timestamp > m.expiry) return 0;
        uint256 spent = m.day == uint64(block.timestamp / 1 days) ? m.spentToday : 0;
        return m.dailyCap - spent;
    }

    function _key(address payer, address agent, uint32 nonce, address merchant)
        private
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(payer, agent, nonce, merchant));
    }
}
