# ADR-0049: Paid boosts map RevenueCat's product id to the store's through RevenueCat's product record

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-09 |
| Deciders | Claude Code (technical lead), from the first staging purchase of ADR-0047 |
| Supersedes | ADR-0047 decision 2's assumption that the purchase record's `product_id` is the store product id, and resolves ADR-0047's first VERIFY-IN-RESEARCH item. The rest of ADR-0047 stands |
| Related | ADR-0047, RB-20, `supabase/functions/_shared/revenuecat/{client,boosts}.ts` |

## Context

On staging (2026-12-09) a RevenueCat Test Store purchase of `meet_boost_30` reached the webhook. The
purchases search found it (`found: 1`) and the apply answered `not_a_boost`, so nothing was
credited. In the API v2 purchase object, `product_id` is **RevenueCat's own product id**
(`prodc17b09a4a9`, the dashboard's "REST API Identifier"), not the store's. The v2 docs describe it
only as "The ID of the product that was purchased" [V: revenuecat.com/docs/api-v2/purchase, read
2026-12-09]. The webhook body does carry the store id, but ADR-0047 decided not to trust the body,
and that stands.

The same test settled ADR-0047's first VERIFY item: searching `store_purchase_identifier` with the
webhook's `transaction_id` finds the purchase. Test Store transaction ids look like
`test_<digits>_<uuid>` [V: staging, 2026-12-09].

## Decision

1. Before a purchase is applied, its `product_id` is resolved to the store identifier with
   `GET /v2/projects/{project_id}/products/{product_id}`. The answer's `store_identifier` is "The
   store product identifier", which is the SKU for a Play one-time product. The call needs the
   permission **`project_configuration:products:read`** [V: revenuecat.com/docs/api-v2/product,
   read 2026-12-09]. The server then maps that store id to minutes as before
   (`meet.boost.paid` → `products`).
2. This holds on both paths: the webhook and `meet-subscription` `boost_sync`. One lookup is made
   per product per invocation. Project Configuration endpoints allow 60 requests a minute [V: same
   page], so a cache longer than one invocation is not needed yet.
3. If RevenueCat cannot be asked, nothing is applied:
   - On the webhook, the answer is 500 and RevenueCat retries.
   - On `boost_sync`, the answer is `ERR_SUBSCRIPTIONS_UNAVAILABLE`, and the webhook credits later.
   - A 403 from a key without the permission counts as this case, not as "no product".
   - A product RevenueCat reports as missing (404, or an empty `store_identifier`) is recorded as
     `unknown_product` and not credited.
   - The event body's `product_id` is never a fallback.
4. `gateway_meet_boost_purchase_apply` is unchanged. It receives the store id in `product_id`,
   plus RevenueCat's id as `rc_product_id`, which it ignores. No migration.

## Consequences

The RevenueCat v2 key needs these permissions:

- `customer_information:subscriptions:read`
- `customer_information:purchases:read`
- `project_configuration:products:read`

Without the third, every boost lookup fails: the webhook keeps retrying, and the sync reports the
store as unavailable. No credit is lost: once the key is fixed, a resent event or a sync credits the
purchase exactly once.
