// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Admin} from "./access/Admin.sol";

/// @notice Merchant checkout for ERC-20 stablecoins. A merchant opens an order with a fixed token
/// and amount, a payer settles it exactly once, and the funds wait in escrow until the refund
/// window closes.
/// @dev NOT AUDITED. See SECURITY.md for the trust assumptions and known limitations.
contract CheckoutRouter is Admin {
    enum Status {
        None,
        Open,
        Paid,
        Refunded,
        Settled,
        Cancelled
    }

    struct Order {
        address merchant;
        address token;
        uint256 amount;
        address payer;
        uint64 expiresAt;
        uint64 settleAfter;
        uint16 feeBps;
        Status status;
    }

    uint16 public constant MAX_FEE_BPS = 500;
    uint64 public constant MAX_REFUND_WINDOW = 30 days;
    uint256 internal constant BPS = 10_000;

    address public feeRecipient;
    uint16 public feeBps;
    uint64 public refundWindow;

    /// @notice Where a registered merchant's settled funds are sent. Zero means not registered.
    mapping(address merchant => address payout) public payoutOf;

    mapping(bytes32 key => Order) private _orders;

    error InvalidFee();
    error InvalidRefundWindow();
    error NotRegistered();
    error AlreadyRegistered();
    error InvalidOrder();
    error OrderExists();
    error OrderNotOpen(Status status);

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

    constructor(address initialOwner, address feeRecipient_, uint16 feeBps_, uint64 refundWindow_)
        Admin(initialOwner)
    {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        if (feeBps_ > MAX_FEE_BPS) revert InvalidFee();
        if (refundWindow_ > MAX_REFUND_WINDOW) revert InvalidRefundWindow();
        feeRecipient = feeRecipient_;
        feeBps = feeBps_;
        refundWindow = refundWindow_;
    }

    // -------------------------------------------------------------------------------------------
    // Merchants and orders
    // -------------------------------------------------------------------------------------------

    function registerMerchant(address payout) external {
        if (payout == address(0)) revert ZeroAddress();
        if (payoutOf[msg.sender] != address(0)) revert AlreadyRegistered();
        payoutOf[msg.sender] = payout;
        emit MerchantRegistered(msg.sender, payout);
    }

    function updatePayout(address payout) external {
        if (payoutOf[msg.sender] == address(0)) revert NotRegistered();
        if (payout == address(0)) revert ZeroAddress();
        payoutOf[msg.sender] = payout;
        emit PayoutUpdated(msg.sender, payout);
    }

    /// @notice Opens an order. The (merchant, orderId) pair can be used once, ever: cancelled and
    /// finished orders keep their id, which is what makes payment replay impossible.
    function createOrder(bytes32 orderId, address token, uint256 amount, uint64 expiresAt)
        external
        whenNotPaused
    {
        if (payoutOf[msg.sender] == address(0)) revert NotRegistered();
        if (orderId == bytes32(0) || token == address(0) || amount == 0) revert InvalidOrder();
        if (expiresAt <= block.timestamp) revert InvalidOrder();

        Order storage order = _orders[orderKey(msg.sender, orderId)];
        if (order.status != Status.None) revert OrderExists();

        order.merchant = msg.sender;
        order.token = token;
        order.amount = amount;
        order.expiresAt = expiresAt;
        order.status = Status.Open;
        emit OrderCreated(msg.sender, orderId, token, amount, expiresAt);
    }

    function cancelOrder(bytes32 orderId) external {
        Order storage order = _orders[orderKey(msg.sender, orderId)];
        if (order.status != Status.Open) revert OrderNotOpen(order.status);
        order.status = Status.Cancelled;
        emit OrderCancelled(msg.sender, orderId);
    }

    // -------------------------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------------------------

    function orderKey(address merchant, bytes32 orderId) public pure returns (bytes32) {
        return keccak256(abi.encode(merchant, orderId));
    }

    function getOrder(address merchant, bytes32 orderId) external view returns (Order memory) {
        return _orders[orderKey(merchant, orderId)];
    }
}
