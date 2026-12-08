# ADR-0045: Meet store products — two iOS subscription groups, and Gold replaces Premium on Play

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-08 |
| Deciders | Claude Code (technical lead), implementing the owner's tier decision of 2026-12-06 (ADR-0036 decision 1) |
| Supersedes | ADR-0036 decision 6's "on iOS each product is an auto-renewable subscription in one group". The rest of decision 6 (every plan renews automatically) stands |
| Related | ADR-0035, ADR-0036, RB-20, `apps/mobile/lib/app/revenuecat_store.dart`, audit 2026-12-08 (Meet billing review) |

## Context

ADR-0036 decision 1 says **Gold includes Premium, and VIP is an add-on that stacks with either**.
Decision 6, written two days later about auto-renewal, put every iOS product in **one**
subscription group. The two cannot both hold: Apple lets a person hold one subscription per group
at a time — "people can only buy one subscription within a group at a time"
[V: developer.apple.com/app-store/subscriptions, read 2026-12-08]. With one group, buying VIP
would replace the member's Premium or Gold instead of adding to it.

Google Play has no groups. Each of `meet_premium`, `meet_gold` and `meet_vip` is its own
subscription, so the opposite failure happens there: a Premium member who buys Gold gets a
**second** subscription next to the first, and pays for both, while Premium adds nothing that Gold
does not already include. The app passed no product-change information to the store, and nothing on
the server cancels a subscription (the server only reads what RevenueCat reports). No store
product existed when this was found (RB-20, 2026-12-06), so nobody has been charged twice.

## Decision

1. **iOS: two subscription groups.** Premium and Gold share one group, with **Gold ranked above
   Premium**, so buying Gold upgrades a Premium subscription in place and Apple handles the
   proration. VIP has a **group of its own**, so it is held alongside either. Every product stays
   an auto-renewable subscription (decision 6 unchanged in that).
2. **Google Play: Gold replaces Premium.** When a member who holds an active Premium from Play buys
   Gold, the app passes the store's product-change information naming the Premium subscription, so
   Play replaces it rather than adding a second one. VIP and boosts never carry it: VIP stacks, and a
   boost is a one-off purchase. The replacement mode is the one in `revenuecat_store.dart`, chosen
   so that every Premium-to-Gold pair is accepted, including a cheaper-per-period one (weekly
   Premium to monthly Gold).
3. **Nothing changes on the server.** RevenueCat reports Premium lapsed and Gold active, which
   `100_meet_tiers_test` already asserts as "an upgrade".

## Consequences

- Whoever creates the App Store products follows RB-20's Tiers section, which now names the two
  groups. Getting this wrong cannot be fixed by an app release: a product's group is set when the
  product is created.
- A member who wants to step down from Gold to Premium does it in the store's own subscription
  settings; the app offers no downgrade button. On iOS that is a downgrade within the group, taking
  effect at renewal; on Play it is a cancellation of Gold and a new Premium.
- Test Store purchases (debug builds) have no groups and no replacement. Upgrade behaviour can only
  be checked with a Play internal-testing build and an App Store sandbox account, and has not been
  yet: `VERIFY-IN-RESEARCH` until a store product exists.
