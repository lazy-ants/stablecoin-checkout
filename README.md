# stablecoin-checkout

[![CI](https://github.com/lazy-ants/stablecoin-checkout/actions/workflows/ci.yml/badge.svg)](https://github.com/lazy-ants/stablecoin-checkout/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Stablecoin merchant checkout for EVM chains: fixed-price orders, escrowed refunds, an atomic fee
split, and spending mandates that let an automated agent pay on a customer's behalf within limits
the customer controls.

> **Not audited.** This code has had no independent security review. Do not put real funds behind
> it without one. Read [SECURITY.md](SECURITY.md) for the trust assumptions and known limitations.

## How it works

```mermaid
sequenceDiagram
    participant M as Merchant
    participant R as CheckoutRouter
    participant P as Payer (or agent)
    M->>R: createOrder(orderId, token, amount, expiresAt)
    P->>R: pay(merchant, orderId, token, amount)
    Note over R: full amount held in escrow
    alt refund window open
        M->>R: refund(orderId)
        R-->>P: full amount back, no fee
    else window closed
        R->>R: settle(merchant, orderId)
        R-->>M: amount minus fee
        R-->>R: fee to the fee recipient
    end
```

An order moves through one path: `Open` → `Paid` → `Refunded` or `Settled`, or `Open` →
`Cancelled`. An order id is used once per merchant, forever, so a payment can never be replayed.

| Step | Who | Rule |
|---|---|---|
| `registerMerchant` | merchant | Sets the payout address. The merchant can change it later. |
| `createOrder` | merchant | Fixes token, amount and expiry. |
| `pay` | payer | Token and amount must match the order exactly. Fails after expiry. |
| `refund` | merchant | Full refund, only while the refund window is open. No fee is charged. |
| `settle` | anyone | After the window: the fee goes to the fee recipient and the rest to the payout, in one transaction. |
| `cancelOrder` | merchant | Only for orders nobody has paid. |

## Agent payments

`AgentMandate` is a registry of spending mandates. A payer grants an agent address:

- one token,
- a per-payment cap and a daily cap,
- a list of merchants the agent may pay,
- an expiry,

and can revoke it at any moment. The agent then calls `payAsAgent(payer, merchant, orderId, token,
amount)` on the router. The router asks the registry to check and charge the mandate **before** it
moves any funds, then pulls the money from the payer through the payer's ERC-20 approval. The agent
never holds the funds, and a refund goes back to the payer, not to the agent.

The registry is bound to one router at construction, and the router accepts it once.

## Safety properties

- **No double payment.** An order id is single use per merchant.
- **Exact price.** The payer states the token and amount; anything else reverts.
- **Fee-on-transfer tokens are rejected** by comparing the balance before and after the transfer.
- **Tokens that return nothing** (and tokens that return `false`) are handled by `SafeTransfer`.
- **Reentrancy guard** on every function that moves funds.
- **Exits stay open while paused.** Pausing stops new orders and payments; refunds and settlement
  keep working.
- **Owner powers are narrow.** The fee is capped at 5% and applies to new orders only; the owner
  cannot touch escrowed funds. `sweepExcess` can only move what is above the escrowed total.
- **Two-step ownership** with no renounce.

## Build and test

Requires [Foundry](https://book.getfoundry.sh/).

```sh
forge install foundry-rs/forge-std --no-git
forge build
forge test                                   # unit and fuzz tests
forge test --match-contract Invariant        # invariant suites only
forge snapshot --no-match-contract Invariant # refresh .gas-snapshot
```

The invariant suites check that the router's balance always equals the funds recorded as escrowed,
that every unit paid in is either escrowed, refunded or settled, that fees never exceed the cap,
and that no agent can exceed its daily cap, pay an unlisted merchant, or pay after revocation or
expiry.

## Deploy

```sh
OWNER=0x... FEE_RECIPIENT=0x... FEE_BPS=100 REFUND_WINDOW=86400 \
  forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --account <keystore-name>
```

`FEE_BPS` defaults to 100 (1%) and `REFUND_WINDOW` to one day. If the broadcasting account is the
owner, the registry is bound to the router in the same run; otherwise the owner must call
`setMandate` on the router once.

## Limits

- Full refunds only; there are no partial refunds.
- The daily cap uses fixed UTC days, so an agent can spend up to twice the cap across a midnight
  boundary.
- A refund does not give the agent its daily budget back.
- Only plain `approve` and `transferFrom` flows are supported; there is no permit or signature
  based payment.
- Rebasing tokens and tokens with transfer hooks are unsupported.

## License

MIT © Lazy Ants
