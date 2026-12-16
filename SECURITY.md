# Security policy

This code is **not audited**. Do not deposit funds you cannot afford to lose.

## Reporting a vulnerability

Please do not open a public issue for security problems. Use GitHub's private vulnerability
reporting: **Security → Report a vulnerability** on this repository. Include a description, the
affected function and a proof of concept (a Foundry test is ideal).

## Trust assumptions

- **Owner.** Can pause, change the fee (at most 5%, new orders only), the fee recipient, the refund
  window (at most 30 days, new orders only), set a per-merchant fee recipient, bind the mandate
  registry once, and sweep tokens above the escrowed total. The owner cannot move escrowed funds,
  cannot change an existing order, and cannot stop refunds or settlement by pausing. The owner can
  redirect the fee of orders that are paid but not yet settled by changing the fee recipient.
  A multisig is strongly recommended.
- **Merchant.** Controls its payout address, including for orders that are paid but not settled. A
  compromised merchant key can redirect those payouts and can also refund them.
- **Payer.** An agent can only spend through a mandate, but the payer's ERC-20 approval to the
  router is shared by every agent and by direct payments. Approve only what you need.
- **Token.** The token contract is trusted to behave like a plain ERC-20.

## Audit-worthy areas

1. **Settlement can be blocked by token blacklists.** Stablecoins that can blacklist an address
   will make `settle` revert if the payout or the fee recipient is blacklisted. The funds stay in
   escrow; the merchant can change its payout and the owner can change the fee recipient, after
   which `settle` works again.
2. **Escrow accounting.** `totalEscrowed` must always equal the sum of paid, unsettled orders and
   must not exceed the router's balance. The invariant suite checks this; it deserves manual review
   of every path that changes order status.
3. **Balance-diff check.** `pay` rejects tokens that deliver less than requested by comparing
   `balanceOf` before and after. A token that misreports balances defeats this check.
4. **Reentrancy.** Functions that move funds use a reentrancy guard and update state before they
   call the token. Tokens with transfer hooks are unsupported.
5. **Mandate consumption.** `AgentMandate.consume` trusts only the bound router. The router calls
   it before pulling funds, and a failure afterwards reverts the whole transaction, including the
   recorded spend.
6. **Daily window.** The cap resets at UTC midnight, so up to twice the daily cap can be spent
   within a short span across midnight.
7. **Mandate replacement.** A new `grant` resets the daily spend and the merchant list. Only the
   payer can call it, but front-ends should make the effect clear.
8. **Refunds and budgets.** A refund does not restore the agent's daily budget.
9. **Order griefing.** A merchant can cancel an open order just before a payment lands; the payer
   loses only gas. Expired unpaid orders stay in `Open` until cancelled.
10. **Rounding.** The fee rounds down, so the merchant keeps any remainder of less than one token
    unit. The fee computation would overflow only for amounts above `2^256 / 500`.

## Out of scope

Front-end and off-chain components, token contracts themselves, and chain-level issues.
