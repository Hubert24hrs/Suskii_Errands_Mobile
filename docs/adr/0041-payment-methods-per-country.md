# ADR-0041: Each country names how its customers pay; the server enforces it

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-08 |
| Deciders | Owner, for the client, in writing (2026-12-08) |
| Supersedes | The apps' fixed list of four methods in every country |
| Related | ADR-0034 (Flutterwave), ADR-0040 (service charge), `docs/research/flutterwave-api.md`, country packs NG and RW, OD-66 |

## Context

The owner, 2026-12-08: "In Nigeria, customer should be able to pay using Card, Bank Transfer and
USSD and service providers can receive money using their banks (traditional banks like FirstBank,
GTB, etc. and fintech banks like OPay, Moniepoint, PalmPay, Kuda etc.)", and "do not add Mobile
Money to Nigeria (Nigeria doesn't use it)". Earlier the same day: Rwanda's customers pay by MTN
MoMo, Airtel Money and card, and "include Bank Transfer in payment in all countries".

The apps offered the same four methods everywhere, so a Nigerian customer was offered mobile
money. Nothing on the server checked the method.

What Flutterwave collects, and where: Pay With Bank Transfer covers Nigeria, Ghana, Egypt and
Kenya [V: Flutterwave support, "Pay With Bank Transfer (PWBT)", read 2026-12-08]. USSD is for
naira [S]. Rwanda's checkout takes card and `mobilemoneyrwanda` [S, VERIFY-IN-RESEARCH for this
merchant account]. Rwanda therefore has neither a bank transfer nor a bank USSD code through
Flutterwave.

## Decision

1. **The pack names the methods.** `config.client.payment_methods` is the ordered list an app
   offers, from `card`, `bank_transfer`, `ussd` and `mobile_money`;
   `config.client.mobile_money_networks` names the networks shown under mobile money; and
   `config.server.payment_options` is the same list in Flutterwave's words, sent with each hosted
   checkout. Nigeria: card, bank transfer, USSD. Rwanda: mobile money (MTN MoMo, Airtel Money)
   and card.
2. **The server enforces it.** `start_payment` refuses a method the country does not name
   (`ERR_INVALID_ARGUMENT`), so an app showing the wrong list still cannot charge by it.
3. **A country cannot go live without a list.** `country_pack_gaps` reports
   `config.client.payment_methods` for a country that takes payments in the app with no list,
   and `config.client.payment_methods.unknown` for a method no app knows. A direct-payment
   country needs none.
4. **The apps show only the pack's methods**, in its order, and card alone when a pack has no
   list. A method an app does not know is dropped, never shown as card.
5. **Payouts are unchanged.** A Nigerian provider is paid into a bank account; the bank list is
   the gateway's own directory, which includes the digital banks. `payments-client` now asks a
   real gateway for it even when payouts still route to the console provider (ADR-0039), so the
   codes a provider picks are the ones a transfer will need. Nigeria names no mobile money
   operator, so `add_payout_account` already refuses a mobile money rail there.

## Consequences

- Rwanda has no bank transfer or bank USSD in the app until a gateway offers them; that is
  **OD-66**. A mobile money payment is approved on the customer's own phone.
- Whether the hosted page honours `payment_options` also depends on a dashboard setting; on the
  current test account it had no visible effect. Bank transfer must be enabled in the Flutterwave
  dashboard (Settings, Business preferences, Payment methods).
- The next country names its own list in its pack, and the go-live gap check holds it until it
  does.
- Whether Flutterwave's bank list answers from Edge Functions without the IP whitelist that
  blocks transfers (ADR-0039) is observed on staging, not assumed.
