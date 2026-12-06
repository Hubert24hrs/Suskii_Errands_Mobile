# ADR-0036: Meet subscription tiers — Premium, Gold and VIP

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-06 |
| Deciders | Owner, in writing (2026-12-06): "these are the subscription level in suskii meet: premium, Gold and VIP … the money should be in $ (usd) and the money should appear in each countries currency"; stacking and prices chosen the same day |
| Supersedes | ADR-0035 decision 2 ("one entitlement, `vip`") and the VIP likes/winks perk. The rest of ADR-0035 (stores, RevenueCat, server reads RevenueCat, opaque customer id) stands |
| Related | ADR-0035, ADR-0026 (Meet v5 design decisions D6, D14, D20), OD-62, OD-64, OD-65, RB-20 |

## Decision

1. **Three RevenueCat entitlements**: `premium`, `gold`, `vip`. **Gold includes Premium; VIP is a
   separate add-on** that stacks with either. The inclusion is configuration (`meet.tiers.gold.includes`)
   read by `private.meet_has_entitlement`, the one place the rule lives.
2. **One `meet_subscriptions` row per entitlement** (primary key `user_id, entitlement`).
   `gateway_meet_subscription_apply` reads each subscription's `entitlements[].lookup_key` from the
   v2 API and applies each entitlement independently; one RevenueCat names no longer loses access.
3. **Perks are configuration** (`meet.tiers`, client-visible) and every feature asks
   `private.meet_has_perk(user, perk)`. Premium: `more_likes`, `more_chats`, `profile_visitors`,
   `direct_requests`, `ad_free`. Gold: `unlimited_likes`, `unlimited_chats`, `see_likes`, `rewind`,
   `extra_tabs`, `full_map`, `weekly_boost`, `event_fee_waiver`. VIP: `priority_visibility`,
   `vip_badge`, `chat_themes`, `read_receipts`. `ad_free` and `event_fee_waiver` are recorded now
   because ads and paid events are planned (owner, 2026-12-06); they ask the same question when built.
4. **Allowances take the best figure** among the member field and every held tier, under `ceiling`.
   "Unlimited" is the ceiling, a fair-use cap against scripts; the paywall must say "fair use".
5. **Prices are USD base prices in the stores**, which localise them per country; the app shows only
   the store's price string. Premium $1.99/wk, $3.99/mo (intro $3.59 for 2 months), $19.99/yr; Gold
   $3.49/wk, $6.99/mo (intro $6.29 for 2 months), $34.99/yr; VIP $3.99/wk. No price is in our code
   or config.

## Consequences

- `my_meet_entitlements()` is the app's one read: entitlements held (inclusions expanded), perks,
  and each subscription's period and renewal. `my_meet_subscription()` keeps its shape for the VIP row.
- The `meet.vip` flag gates the whole paywall, all three tiers; it was not renamed, to avoid a
  second readiness checklist for the same RevenueCat setup.
- Four perks conflict with Meet safety decisions and are not built until the owner chooses (OD-64).
