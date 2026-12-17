# ADR-0035: Meet VIP through Google Play Billing and Apple IAP, managed by RevenueCat

| | |
|---|---|
| Status | Accepted, for the subscription only |
| Date | 2026-12-06 |
| Deciders | Owner, in writing (2026-12-05): "use Google play billing for android payments and Apple IAP for ios payment for the subscription and use RevenueCat for subscription management" |
| Supersedes | ADR-0028 **for the VIP subscription only**: the server no longer calls the Play Developer API or listens to RTDN for VIP; RevenueCat does both and we read its answer. ADR-0028 still governs Cowrie packs (consumables), which this ADR does not build |
| Related | ADR-0026 (Meet v5), ADR-0027 (Cowries), ADR-0034 (errand payments: Flutterwave, unrelated to this), OD-43, OD-45, OD-51, OD-61, `docs/research/revenuecat-api.md`, RB-20 |

## Context

Meet VIP is a digital subscription sold inside the app. Store rules require Google Play Billing on
Android and Apple In-App Purchase on iOS for that kind of good, so Flutterwave (ADR-0034), which
carries errand money, cannot be used here. ADR-0028 planned to verify Play purchases ourselves.
The owner chose RevenueCat to manage the subscription instead: one SDK for both stores, receipt
validation, renewals, grace periods and refunds handled by the vendor.

The server must stay the source of truth for what a person is entitled to (spec non-negotiable),
so the app cannot simply tell us it is VIP.

## Decision

1. **The app buys through the RevenueCat SDK** (`purchases_flutter`), which uses Play Billing and
   StoreKit. It logs in to RevenueCat with an opaque id we mint, `meet_billing_customer_ref()`,
   never the Supabase user id or a phone number, so nothing personal reaches RevenueCat.
2. **One entitlement, `vip`.** Products are configured in RevenueCat, Play Console and App Store
   Connect; the app shows prices only from the store (`priceString`), never from our config.
3. **The server reads RevenueCat; it never trusts the client.** Two doors, both ending in
   `gateway_meet_subscription_apply` (service_role only), which stores RevenueCat's own
   `gives_access` verdict, status, store, environment and period end:
   - `revenuecat-webhook`: RevenueCat's events, authenticated by a fixed Authorization value
     compared in constant time (RevenueCat has no signature `[V]` docs/research/revenuecat-api.md),
     stored raw in `webhook_events` and de-duplicated on `event.id`. The event is only a trigger:
     the handler re-reads the customer's subscriptions from the v2 API, so a replayed, reordered or
     forged event cannot change the outcome.
   - `meet-subscription` `{action: "sync"}`: the app's "check now" after a purchase or restore,
     with the user's session. It asks the same API for the caller's own customer id only.
4. **The perk is applied in one place**, `private.meet_allowance`: a VIP caller gets the `vip`
   figure that `meet.limits.likes_per_day` and `meet.limits.winks_per_day` have carried since M1
   (200 likes and 100 winks a day instead of 50 and 10), still under `ceiling`. Other VIP perks in
   design §5 are not built and the app does not advertise them.
5. **VIP ends on time even if a webhook is lost**: `meet_is_vip` also checks
   `current_period_ends_at`, so a missed EXPIRATION cannot extend access.
6. **Sandbox purchases count while `meet.vip.accept_sandbox` is true** (server-only config,
   default true), because Play license testers buy against the production backend (ADR-0028's
   finding). Set it to false once real sales start if testers should lose the perk.
7. **Behind `meet.vip`**, the flag that has existed since M1 and is off. The paywall is hidden
   until it is on.

## Consequences

- RevenueCat is a new processor of purchase metadata (store, product, dates; no name, no phone).
  The privacy notice and the DPIA's processor list need a line (OD-61).
- RevenueCat charges a share of revenue above its free tier `[S]` pricing page; that cost belongs in
  `cost-model.md` once the owner picks a plan.
- Refunds and cancellations happen in the stores, never through us; RevenueCat's
  CANCELLATION/EXPIRATION events reach us through the webhook.
- **Testing needs the store**: Play Billing works only for the package Google Play distributed
  (`com.suskiierrands.app`) to a license tester, so a sideloaded staging build cannot buy. The
  end-to-end test is an internal-testing release (RB-20).
- Owner setup before anything works: RevenueCat project with Android and iOS apps; Play service
  account credentials in RevenueCat (can take up to 36 hours to start working `[V]` RevenueCat
  docs); the `vip` entitlement and an offering; Play Console subscription with a base plan; App
  Store Connect subscription group for iOS; the webhook URL and Authorization value; a v2 secret
  key. Secrets: `REVENUECAT_WEBHOOK_AUTH`, `REVENUECAT_V2_SECRET_KEY`, `REVENUECAT_PROJECT_ID`
  (Edge Functions); `REVENUECAT_ANDROID_KEY`, `REVENUECAT_IOS_KEY` (public SDK keys, app
  dart-defines).

## Notes

- **2026-12-17, audit 2026-12-14 M.3.** Decision 6's default is reversed in code:
  `20261215120300_meet_area_counts_and_sandbox_off` ships `meet.vip.accept_sandbox` as `false`,
  and `private.meet_accepts_sandbox()` treats only a JSON `true` as on, so a missing or malformed
  value no longer accepts store test purchases (a malformed one used to make every entitlement
  check raise `22P02`). The dev seed turns it on; staging opts in by hand through the audited config
  path; a production-shaped backend turns it on only for a license-test window and off again before
  real sales (RB-20). The decision text above is left as accepted; **a superseding ADR is needed**
  to record the new default. Branch `fix/audit-open-findings`, not yet merged.
