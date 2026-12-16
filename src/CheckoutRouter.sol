// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Admin} from "./access/Admin.sol";
import {IAgentMandate} from "./interfaces/IAgentMandate.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {SafeTransfer} from "./libraries/SafeTransfer.sol";

/// @notice Merchant checkout for ERC-20 stablecoins. A merchant opens an order with a fixed token
/// and amount, a payer settles it exactly once, and the funds wait in escrow until the refund
/// window closes.
/// @dev NOT AUDITED. See SECURITY.md for the trust assumptions and known limitations.
contract CheckoutRouter is Admin {
    using SafeTransfer for address;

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

    /// @notice The registry that authorises agent payments. Set once by the owner.
    IAgentMandate public mandate;

    /// @notice Where a registered merchant's settled funds are sent. Zero means not registered.
    mapping(address merchant => address payout) public payoutOf;

    /// @notice Optional per-merchant fee recipient (for example a reseller). Only the owner sets it:
    /// if merchants could set it themselves they could route the protocol fee to themselves.
    mapping(address merchant => address recipient) public feeRecipientOverride;

    mapping(bytes32 key => Order) private _orders;

    /// @notice Sum of the funds held for paid, unsettled orders, per token.
    mapping(address token => uint256) public totalEscrowed;

    uint256 private _lock = 1;

    error InvalidFee();
    error InvalidRefundWindow();
    error NotRegistered();
    error AlreadyRegistered();
    error InvalidOrder();
    error OrderExists();
    error OrderNotOpen(Status status);
    error OrderExpired();
    error TokenMismatch();
    error AmountMismatch();
    error FeeOnTransferToken();
    error Reentrancy();
    error RefundWindowClosed();
    error RefundWindowOpen();
    error NothingToSweep();
    error MandateNotSet();
    error MandateAlreadySet();
    error MandateRouterMismatch();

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
    event OrderPaid(
        address indexed merchant,
        bytes32 indexed orderId,
        address indexed payer,
        address token,
        uint256 amount,
        uint16 feeBps,
        uint64 settleAfter
    );

    event MandateSet(address indexed mandate);
    event AgentPaid(address indexed agent, address indexed payer, bytes32 indexed orderKey);
    event FeeUpdated(uint16 previousBps, uint16 newBps);
    event FeeRecipientUpdated(address indexed previousRecipient, address indexed newRecipient);
    event MerchantFeeRecipientSet(address indexed merchant, address indexed recipient);
    event RefundWindowUpdated(uint64 previousWindow, uint64 newWindow);
    event ExcessSwept(address indexed token, address indexed to, uint256 amount);
    event OrderRefunded(
        address indexed merchant, bytes32 indexed orderId, address indexed payer, uint256 amount
    );
    event OrderSettled(
        address indexed merchant,
        bytes32 indexed orderId,
        address payout,
        uint256 net,
        address feeRecipient,
        uint256 fee
    );

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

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
    // Payment
    // -------------------------------------------------------------------------------------------

    /// @notice Pays an open order from the caller's balance. The caller must have approved this
    /// contract for `amount`. `token` and `amount` must match the order exactly, so a payer is
    /// never charged something other than what they saw.
    function pay(address merchant, bytes32 orderId, address token, uint256 amount)
        external
        nonReentrant
        whenNotPaused
    {
        _pay(msg.sender, merchant, orderId, token, amount);
    }

    /// @notice Pays an open order on `payer`'s behalf. The caller is the agent. The payer must have
    /// granted the caller a mandate covering this token, merchant and amount, and must have
    /// approved this contract for the token. The mandate is checked and charged before any funds
    /// move, and a refund later returns the money to the payer, not to the agent.
    function payAsAgent(
        address payer,
        address merchant,
        bytes32 orderId,
        address token,
        uint256 amount
    ) external nonReentrant whenNotPaused {
        IAgentMandate registry = mandate;
        if (address(registry) == address(0)) revert MandateNotSet();
        registry.consume(payer, msg.sender, merchant, token, amount);
        _pay(payer, merchant, orderId, token, amount);
        emit AgentPaid(msg.sender, payer, orderKey(merchant, orderId));
    }

    function _pay(address payer, address merchant, bytes32 orderId, address token, uint256 amount)
        internal
    {
        Order storage order = _orders[orderKey(merchant, orderId)];
        if (order.status != Status.Open) revert OrderNotOpen(order.status);
        if (block.timestamp > order.expiresAt) revert OrderExpired();
        if (token != order.token) revert TokenMismatch();
        if (amount != order.amount) revert AmountMismatch();

        uint64 settleAfter = uint64(block.timestamp) + refundWindow;
        order.status = Status.Paid;
        order.payer = payer;
        order.settleAfter = settleAfter;
        order.feeBps = feeBps;
        totalEscrowed[token] += amount;

        _pull(token, payer, amount);
        emit OrderPaid(merchant, orderId, payer, token, amount, feeBps, settleAfter);
    }

    /// @dev Rejects tokens that deliver less than requested (fee-on-transfer, rebasing on
    /// transfer), because escrow accounting assumes the full amount arrived.
    function _pull(address token, address from, uint256 amount) private {
        uint256 before = IERC20(token).balanceOf(address(this));
        token.safeTransferFrom(from, address(this), amount);
        if (IERC20(token).balanceOf(address(this)) - before != amount) revert FeeOnTransferToken();
    }

    // -------------------------------------------------------------------------------------------
    // Refund and settlement
    // -------------------------------------------------------------------------------------------

    /// @notice Returns the full payment to the payer. Only the merchant can do this, and only while
    /// the refund window is open. No fee is charged on a refunded order. Works while paused, so
    /// an emergency stop never traps a payer's money.
    function refund(bytes32 orderId) external nonReentrant {
        Order storage order = _orders[orderKey(msg.sender, orderId)];
        if (order.status != Status.Paid) revert OrderNotOpen(order.status);
        if (block.timestamp >= order.settleAfter) revert RefundWindowClosed();

        address token = order.token;
        address payer = order.payer;
        uint256 amount = order.amount;
        order.status = Status.Refunded;
        totalEscrowed[token] -= amount;

        token.safeTransfer(payer, amount);
        emit OrderRefunded(msg.sender, orderId, payer, amount);
    }

    /// @notice Releases the escrow of a paid order once its refund window has closed: the fee goes
    /// to the fee recipient and the remainder to the merchant payout, in one transaction. Anyone
    /// may call this; the recipients are fixed by state, not by the caller.
    function settle(address merchant, bytes32 orderId) external nonReentrant {
        Order storage order = _orders[orderKey(merchant, orderId)];
        if (order.status != Status.Paid) revert OrderNotOpen(order.status);
        if (block.timestamp < order.settleAfter) revert RefundWindowOpen();

        address token = order.token;
        uint256 amount = order.amount;
        (uint256 fee, uint256 net) = splitAmount(amount, order.feeBps);
        address to = payoutOf[merchant];
        address feeTo = feeRecipientFor(merchant);

        order.status = Status.Settled;
        totalEscrowed[token] -= amount;

        token.safeTransfer(to, net);
        if (fee != 0) token.safeTransfer(feeTo, fee);
        emit OrderSettled(merchant, orderId, to, net, feeTo, fee);
    }

    /// @notice The fee rounds down, so the merchant keeps any remainder and `fee + net == amount`.
    function splitAmount(uint256 amount, uint16 bps)
        public
        pure
        returns (uint256 fee, uint256 net)
    {
        fee = (amount * bps) / BPS;
        net = amount - fee;
    }

    // -------------------------------------------------------------------------------------------
    // Owner controls
    // -------------------------------------------------------------------------------------------

    /// @notice Changes the fee charged on orders paid from now on. Orders already paid keep the
    /// fee they were paid under.
    function setFeeBps(uint16 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert InvalidFee();
        emit FeeUpdated(feeBps, newFeeBps);
        feeBps = newFeeBps;
    }

    function setFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        emit FeeRecipientUpdated(feeRecipient, newRecipient);
        feeRecipient = newRecipient;
    }

    /// @notice Binds the mandate registry. One time only: swapping it later would let a new
    /// registry authorise spending from existing approvals. The registry must name this router.
    function setMandate(address registry) external onlyOwner {
        if (address(mandate) != address(0)) revert MandateAlreadySet();
        if (registry == address(0)) revert ZeroAddress();
        if (IAgentMandate(registry).router() != address(this)) revert MandateRouterMismatch();
        mandate = IAgentMandate(registry);
        emit MandateSet(registry);
    }

    /// @notice Routes one merchant's fee to a different address. The zero address clears it.
    function setMerchantFeeRecipient(address merchant, address recipient) external onlyOwner {
        feeRecipientOverride[merchant] = recipient;
        emit MerchantFeeRecipientSet(merchant, recipient);
    }

    /// @notice Changes the refund window for orders paid from now on.
    function setRefundWindow(uint64 newWindow) external onlyOwner {
        if (newWindow > MAX_REFUND_WINDOW) revert InvalidRefundWindow();
        emit RefundWindowUpdated(refundWindow, newWindow);
        refundWindow = newWindow;
    }

    /// @notice Recovers tokens that were sent to this contract by mistake. Only the amount above
    /// what is escrowed for paid orders can move, so customer funds are never reachable.
    function sweepExcess(address token, address to) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        uint256 balance = IERC20(token).balanceOf(address(this));
        uint256 escrowed = totalEscrowed[token];
        uint256 excess = balance > escrowed ? balance - escrowed : 0;
        if (excess == 0) revert NothingToSweep();
        token.safeTransfer(to, excess);
        emit ExcessSwept(token, to, excess);
    }

    // -------------------------------------------------------------------------------------------
    // Views
    // -------------------------------------------------------------------------------------------

    function feeRecipientFor(address merchant) public view returns (address) {
        address override_ = feeRecipientOverride[merchant];
        return override_ == address(0) ? feeRecipient : override_;
    }

    function orderKey(address merchant, bytes32 orderId) public pure returns (bytes32) {
        return keccak256(abi.encode(merchant, orderId));
    }

    function getOrder(address merchant, bytes32 orderId) external view returns (Order memory) {
        return _orders[orderKey(merchant, orderId)];
    }
}
