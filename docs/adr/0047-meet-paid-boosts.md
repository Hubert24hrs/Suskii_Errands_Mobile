# ADR-0047: Paid Meet boosts — store consumables credited by the server from RevenueCat

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-09 |
| Deciders | Owner (prices, 2026-12-09); Claude Code (technical lead, design) |
| Supersedes | ADR-0037's "Not built" line: "Paid one-off boosts ... would be a store consumable through RevenueCat, which needs Play products first". The rest of ADR-0037 stands |
| Related | ADR-0035 (RevenueCat), ADR-0036 (tiers), ADR-0037 (weekly boost), ADR-0045 (store products), RB-20, `20261210120000_meet_paid_boosts.sql`, `revenuecat-webhook`, `meet-subscription` |

## Context

The boost sheet has offered 30, 45 and 60 minutes since the Explore redesign (ADR-0038), but the
buy button was always disabled because the server could not credit a paid boost. Gold's free
weekly boost (ADR-0037) was the only way to be boosted.

**Owner decision, 2026-12-09:** 30 minutes for USD 1.25, 45 minutes for USD 1.45, 60 minutes for
USD 2.00. These are the store list prices; each store converts them for other currencies, and the
app only ever shows the store's own localised `priceString`.

## Decision

1. **A boost is a one-time consumable** in each store, sold through RevenueCat in an offering
   named `boosts`. Product identifiers, the same on Google Play, the App Store and the RevenueCat
   Test Store:

   | Product id | Minutes | Price (owner, 2026-12-09) |
   |---|---|---|
   | `meet_boost_30` | 30 | USD 1.25 |
   | `meet_boost_45` | 45 | USD 1.45 |
   | `meet_boost_60` | 60 | USD 2.00 |

   In the `boosts` offering, give each package a custom identifier equal to its product id
   (`meet_boost_30`, …); the app's `meetBoostPackage` matches on the minutes in either. On Play
   these are one-time products left **consumable** (RevenueCat's default; "If you don't configure
   it as a non-consumable, we will automatically consume the purchase" [V:
   revenuecat.com/docs/getting-started/entitlements/android-products, read 2026-12-09]). They carry
   no entitlement: a boost is not access, it is a credited window.

2. **The server maps product id → minutes** (`remote_config` `meet.boost.paid` → `products`).
   Nothing the app sends chooses a length. A product id with a `:suffix` falls back to the part
   before it (VERIFY-IN-RESEARCH: RevenueCat documents the `<id>:<base_plan>` form only for Play
   subscriptions).

3. **Credited only from RevenueCat's own record of the purchase.** Two paths reach
   `gateway_meet_boost_purchase_apply` (service_role only), and both look the store transaction id
   up with `GET /v2/projects/{project_id}/purchases?store_purchase_identifier=…` ("Search one-time
   purchases", permission `customer_information:purchases:read` [V:
   revenuecat.com/docs/api-v2/purchase, read 2026-12-09]), then apply what that answer says:
   - **The webhook**, on `NON_RENEWING_PURCHASE` ("a customer has made a purchase that won't
     auto-renew"), `CANCELLATION` ("a subscription or non-renewing purchase was canceled or
     refunded") and `REFUND_REVERSED` [V: revenuecat.com/docs/integrations/webhooks/event-types-and-fields,
     read 2026-12-09], using the event's `transaction_id`. The event body's product, price and
     customer are never used. A `NON_RENEWING_PURCHASE` whose purchase RevenueCat cannot find
     answers 500 so RevenueCat retries (five times over about 80 minutes).
   - **`meet-subscription` `boost_sync`**, which the app calls after a purchase with the
     `StoreTransaction.transactionIdentifier` the SDK returned. The id is a lookup key: a purchase
     is applied only if RevenueCat's record names the caller's own `customer_ref` as its
     `customer_id` or `original_customer_id`. It shares `sync`'s ten-second claim, so it cannot
     spend the v2 key's rate limit.

4. **Idempotent, keyed twice.** `meet_boost_purchases.rc_purchase_id` (RevenueCat's purchase `id`)
   is unique and so is `(store, store_transaction_id)`. A replayed webhook, a sync racing the
   webhook, or a second RevenueCat record of one store transaction credits nothing twice; a
   purchase already credited to one person is never re-attributed (`owner_mismatch`, audited).

5. **A credited boost starts at once, or straight after the one running**, so boosts never
   overlap (the same advisory lock as the free weekly boost). `meet_boost_status()` reports
   `active_until` to the end of the queue and a new `paid_enabled`.

6. **Refunds take back what is left.** RevenueCat's `status` on the purchase is `owned` or
   `refunded` [V: revenuecat.com/docs/api-v2/purchase]. On `refunded`: a boost not yet started is
   deleted (`unused`), a running one ends now (`ended_early`), a finished one is recorded
   (`after_use`), and a refund seen before any credit is recorded (`before_credit`) so a later
   `owned` read cannot credit it. A reversed refund (App Store only) is audited, not re-granted:
   support decides.

7. **Paid but not credited is recorded, never dropped.** A buyer with no Meet profile, or a
   sandbox purchase while `meet.vip.accept_sandbox` is false, gets a `not_credited` row with the
   reason, for support (RB-20).

8. **Who may buy.** The sheet sells a boost only when `paid_enabled` is true (the `meet.vip` flag,
   which already gates every Meet store purchase and carries the store readiness checklist, and
   `meet.boost.paid.enabled`) **and** the store returns a package in the `boosts` offering.
   Otherwise it says "Coming soon" as before. `enabled` only closes the button: a purchase in
   flight when it is switched off is still credited.

9. **Who reads what.** `meet_boost_purchases` has forced RLS; a buyer reads their own rows'
   product, minutes, status and dates. RevenueCat's ids, the store transaction id and the event id
   are not client-readable. No client role can write it or call the apply function. pgTAP:
   `106_meet_paid_boosts_test.sql`.

## Consequences

- The RevenueCat v2 key needs `customer_information:purchases:read` as well as the subscription
  permissions it has. Without it every boost lookup fails: the webhook retries and `boost_sync`
  answers `ERR_SUBSCRIPTIONS_UNAVAILABLE`.
- Money stays with the stores (USD list prices; RevenueCat reports revenue in USD as a float,
  which we do not store). Nothing reaches the ledger.
- No new personal data: the row holds RevenueCat's purchase id and the store transaction id
  against the user. It is erased with the account (`ON DELETE CASCADE`). DPIA unchanged in kind
  from ADR-0035.

## VERIFY-IN-RESEARCH

- That the purchases search's `store_purchase_identifier` matches the webhook's `transaction_id`
  and the SDK's `transactionIdentifier`. RevenueCat describes it as "the `transactionId` of any
  transaction in an Apple App Store purchase, or any order ID from a Google Play Store purchase"
  and the webhook's `transaction_id` only as "Transaction identifier from the store". If they do
  not match, purchases are not found: the webhook returns 500 (visible as failed deliveries in
  RevenueCat) and nothing is credited, which fails safe. First staging test decides it (RB-20).
- Whether the RevenueCat **Test Store** supports one-time products and what its transaction ids
  look like. Its page says test purchases "behave like real purchases and subscriptions" without
  naming consumables.
- Which `cancel_reason` a refunded consumable carries. We do not read it: the purchase's `status`
  decides.
- Whether a Play one-time product's RevenueCat product id can carry a suffix (decision 2).

## Notes

- **2026-12-17, audit 2026-12-14 M.2.** Decision 7 said a `not_credited` purchase is recorded for
  support; nothing ever read it again, and a replay answered `already_applied`, which the app shows
  as credited. `20261215120350_meet_boost_credit_owed` adds the `meet-owed-boosts` sweep (pg_cron,
  every minute): an owed purchase is credited once the buyer's profile is active, discoverable, not
  paused, not held and allowed into Meet, and a sandbox purchase once the environment accepts them.
  A replay of an owed purchase now answers `credited` or `not_credited`. Support refunds through the
  store only when a profile never becomes visible again. The decision above stands as recorded;
  **a superseding ADR should restate decision 7** with the sweep. Branch `fix/audit-open-findings`,
  not yet merged.
