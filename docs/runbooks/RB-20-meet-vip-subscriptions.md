# RB-20 — Meet VIP: a purchase did not unlock VIP, or VIP did not end

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | SEV3 (money is held by the store, not by us; nobody loses funds) |
| Last rehearsed | not yet |
| Related | ADR-0035, `revenuecat-webhook`, `meet-subscription`, `gateway_meet_subscription_apply`, RevenueCat dashboard |

## Symptoms

- A person paid in Google Play or the App Store and Meet still shows the free limits.
- A person cancelled or was refunded and still has VIP after the period end.
- `webhook_events` rows with `gateway = 'revenuecat'` and `processed_at IS NULL` piling up.
- RevenueCat's webhook page shows failed deliveries (anything but 200).

## Impact

Meet tier perks only: Premium and Gold allowances (likes, winks, chats) and VIP's badge, chat themes, read receipts and priority. No errand money is involved. The store holds the money and
refunds through its own flows.

## Immediate actions (first 5 minutes)

1. Is RevenueCat configured on this project? The three Edge Function secrets must exist:
   `supabase secrets list --project-ref <ref>` should list `REVENUECAT_WEBHOOK_AUTH`,
   `REVENUECAT_V2_SECRET_KEY` and `REVENUECAT_PROJECT_ID` (names only; never print values).
   Missing → the webhook answers 503 and `sync` answers `ERR_SUBSCRIPTIONS_UNAVAILABLE`.
2. Is the `meet.vip` flag on for the person's country? Off hides the paywall but does not remove
   an existing subscription.
3. Unprocessed events:
   ```sql
   SELECT id, gateway_event_id, attempts, error, received_at
   FROM public.webhook_events WHERE gateway = 'revenuecat' AND processed_at IS NULL
   ORDER BY received_at DESC LIMIT 20;
   ```
   Rising `attempts` with no error means the v2 API call is failing (key revoked, wrong project id,
   or RevenueCat down). RevenueCat retries five times, then stops.

## Diagnosis

- Find the person's RevenueCat id: `SELECT customer_ref FROM public.meet_billing_customers WHERE user_id = '<uuid>';`
  Look that id up in the RevenueCat dashboard. If RevenueCat shows no purchase under it, the app
  bought while logged in as an anonymous id: the app must call `logIn(customer_ref)` before
  purchasing (or the purchase is later transferred, which our webhook follows through
  `transferred_to` and aliases).
- Current stored state: `SELECT * FROM public.meet_subscriptions WHERE user_id = '<uuid>';`
  `environment = 'sandbox'` counts only while `meet.vip.accept_sandbox` is true.
  Since 2026-12-17 (`20261215120300`, audit M.3) the switch **ships `false`** and only a JSON
  `true` turns it on; a missing or malformed value means off. Staging must opt in after every fresh
  deploy of that migration (see *Sandbox purchases* below).
- `error = 'unknown_customer'` on a processed event: the app user id was not one we minted.

## Fix

- After fixing configuration, ask the person to open the paywall and tap Restore (which calls
  `sync`), or resend the event from RevenueCat's dashboard. Either makes the server re-read
  RevenueCat; there is no operator path that grants VIP without RevenueCat's answer.
- Never write `meet_subscriptions` by hand: the next RevenueCat read would overwrite it, and a hand
  grant has no store record behind it.

## Verification

`SELECT is_vip FROM public.my_meet_subscription()` as the person (or `private.meet_is_vip('<uuid>')`
as an operator) returns true, and the app shows VIP after `sync`.

## Test path (internal testing)

Play Billing only works in a build Google Play delivered, so: upload to internal testing, tick the
tester's list on Play Console's *Licence testing* page (*Manage account*, then *Licence testing*) and
save, install from the Play link, buy.

**Without that tick the purchase is real.** Being on the internal testing track is not enough:
"Users incur actual charges for test track purchases unless the user is a license tester"
([Google](https://developer.android.com/google/play/billing/test/setup) `[V]`, read 2026-12-23). The
page belongs to the developer account, not to the app, so it did not come along when the app moved to
the organisation account: **on 2026-12-23 no list was ticked there** ("Suskii internal" is the one to
tick). Before paying, look at Google's own payment sheet: it must name a **test card**. If it names a
real card, cancel.

A test week or month lasts five minutes and a test year thirty, and a plan renews at most six times
([Google](https://developer.android.com/google/play/billing/test/subscriptions) `[V]`), which exercises
RENEWAL and EXPIRATION events quickly.

## Switching `meet.vip` on

`meet.vip` has its own readiness tiers (ADR-0035), separate from the Cowries tiers of ADR-0028:

| Tier | Items |
|---|---|
| `vip_testers` (flag with `testers_only`) | `payments_profile_ok`, `products_created`, `revenuecat_configured` (ticked by a super admin in the console, with MFA), `revenuecat_webhook_received` (automatic: true once `revenuecat-webhook` has processed one event, and RevenueCat's own *Send test event* counts) |
| `vip` (everyone) | the above plus `merchant_bank_tax_done`, `license_tests_passed`, `owner_od51_revenue`, `supabase_plan_upgraded`, `backups_running` |

`private.meet_readiness_missing('vip_testers')` lists what is still open. Never tick an item that
has not happened: the trigger is the control and the console's audit row is the record.

### On production, the same day as Meet (OD-87)

Two steps, each with the owner's yes in writing. With one super admin nobody can sign a proposal, so
each runs in production's SQL editor; `audit.log` keeps it. The readiness trigger refuses a step whose
items are not ticked.

1. **For the testers, before release day** (RB-08, line d). **Done on production on 2026-12-23, 18:17
   UTC**; `meet.vip.accept_sandbox` has been `true` there since, and step 2 puts it back. Check first
   that Google Play has a price for every plan and boost in each open country (Monetize, then each
   product): one without a price there cannot be bought there. Looked at on 2026-12-23: the seven plans (175 countries) and the three
   boosts (174) are active; VIP costs NGN 10,500 a week in Nigeria and USD 6.99 in Rwanda, the 30 minute
   boost NGN 1,880 and USD 1.25. Rwanda has no currency of its own in Google Play and stands in the
   price table under *Other countries/regions (USD)*. The owner agreed to this step on 2026-12-23. The
   buyer is on Play's *Licence testing* list (ticked on 2026-12-23; *Test path* above: check it each time), so the store
   charges nothing, is on `private.meet_testers`, and has the build that Play delivers.

   ```sql
   DO $$
   BEGIN
     INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, payload, client_visible)
     VALUES ('meet.vip', NULL, true, 100, '{"testers_only": true}'::jsonb, true)
     ON CONFLICT (key, country_code) DO UPDATE
       SET enabled = true, rollout_pct = 100, payload = EXCLUDED.payload;
     UPDATE public.remote_config SET value = 'true'::jsonb
     WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
     IF NOT FOUND THEN
       RAISE EXCEPTION 'meet.vip.accept_sandbox has no row';
     END IF;
   END $$;
   ```

   Buy Premium, change it to Gold (one subscription is left in Google Play, not two), buy VIP and a
   boost, look each one up on the server (*Triage* above), then cancel the plans. After that
   `license_tests_passed` can be ticked.

   **Result on production, 2026-12-23** (build 39, Google's test card, nothing charged): Premium at
   18:25 UTC; Gold at 18:29, and Premium lost its access at once; VIP at 18:29; the 30 minute boost at
   18:30, which waited its turn behind the free boost of the day; renewals every few minutes; both
   plans cancelled at 18:38 and ended at 18:40. Google Play listed Gold and VIP only, and the app then
   showed no plan. `license_tests_passed` was ticked at 19:00. *Restore purchases*, a refund of a Meet
   purchase and a payment that Google holds back have not been tried.
2. **For everybody, after Meet itself is open** (RB-08, line f). Test purchases stop counting in the
   same statement:

   ```sql
   DO $$
   DECLARE
     v_missing text[] := private.meet_readiness_missing('vip');
   BEGIN
     IF cardinality(v_missing) > 0 THEN
       RAISE EXCEPTION 'Paid plans stay closed. Not ticked yet: %', array_to_string(v_missing, ', ');
     END IF;
     IF NOT EXISTS (SELECT 1 FROM public.feature_flags f
                    WHERE f.key = 'meet.v5' AND f.country_code IS NULL AND f.enabled AND f.rollout_pct = 100
                      AND NOT coalesce(f.payload ->> 'testers_only' = 'true', false)) THEN
       RAISE EXCEPTION 'Paid plans stay closed. Meet itself is not open yet';
     END IF;
     UPDATE public.remote_config SET value = 'false'::jsonb
     WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
     UPDATE public.feature_flags SET enabled = true, rollout_pct = 100, payload = payload - 'testers_only'
     WHERE key = 'meet.vip' AND country_code IS NULL;
     IF NOT FOUND THEN
       RAISE EXCEPTION 'Paid plans stay closed. The switch has no row: run step 1 first';
     END IF;
   END $$;
   ```

**To stop selling at once:** `UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.vip';`.
Plans people already have go on, and renew, in Google Play.

## Staging state (2026-12-06)

Both functions are deployed to suskii-staging and `REVENUECAT_WEBHOOK_AUTH` is set there. The test
event was received (401 for a wrong key, 200, `duplicate` on replay), so `revenuecat_webhook_received`
is done; the other three `vip_testers` items are open because no RevenueCat project or Play
subscription exists yet. Verified against the deployed functions: `sync` answers 503
`ERR_SUBSCRIPTIONS_UNAVAILABLE` without a RevenueCat project; an `INITIAL_PURCHASE` webhook whose
body claims VIP is stored without its subscriber attributes, left unprocessed and answered 500, and
grants nothing; a client cannot call `gateway_meet_subscription_apply` or read `meet_subscriptions`.
With RevenueCat's v2 answer simulated through the service-role door (a check made before
`20261206150000`, when VIP still lifted the allowances; since then Premium and Gold do): active → VIP (likes 50 → 200,
winks 10 → 100), cancelled → VIP to period end with `will_renew` false, expired → not VIP.

## Tiers: Premium, Gold and VIP (ADR-0036)

Three RevenueCat entitlements with lookup keys exactly `premium`, `gold` and `vip`. Attach each
store product to **one** entitlement (Gold products to `gold` only: the server adds Premium itself).
The server applies each entitlement separately, so check a person with:

```sql
select entitlement, gives_access, status, current_period_ends_at
from public.meet_subscriptions where user_id = '<uuid>';
select private.meet_entitlements('<uuid>');   -- inclusions expanded
```

| Symptom | Likely cause |
|---|---|
| Bought Gold, has no Premium perk | `meet.tiers.gold.includes` edited away |
| Bought a tier, server has nothing | The product is attached to no entitlement, or the lookup key differs from the three above (the webhook logs `result: none`) |
| Perk missing for a holder | The perk is not in `meet.tiers.<tier>.perks`; moving perks is a config change, no deploy |
| Perks vanish for a few minutes at every renewal | The store charges at the period end and RevenueCat's webhook reaches us after it (seven minutes on the Test Store, 2026-12-06). A plan with `auto_renewal_status = 'will_renew'` keeps its perks for `meet.vip.renewal_grace_minutes` (server-only, default 60, capped at 1440) past its period end; a plan set to lapse ends with its period. Raise the grace if renewals arrive later than that; never set it to cover a lapse |

Store products are created at the USD base prices in ADR-0036; Play Console and App Store Connect
localise them per country. Never put a price in config or code.

**Groups and upgrades (ADR-0045).** App Store Connect: **two subscription groups** — Premium and
Gold in one, with Gold ranked above Premium, and VIP alone in the other. A product's group cannot be
changed after it is created, and a single group would make VIP replace the member's Premium or Gold
instead of stacking. Play Console: one subscription per tier (`meet_premium`, `meet_gold`,
`meet_vip`); the app asks Play to *replace* an active Premium when the member buys Gold, so check
an upgrade on an internal-testing build ends with one Play subscription, not two.

## Perks (ADR-0037)

- Move a perk between tiers by editing `meet.tiers` in remote config. It applies at once.
- "Boost doesn't show": check `meet_boosts` for a live row. The spotlight reaches only people whose pool contains the booster, and at most two a day each.
- "I can't see read ticks": seeing the other person's marker is VIP, and the other person must not have turned receipts off.
- A requests complaint: `meet_reach_requests` holds the note and its status. A declined sender cannot ask again for `meet.reach.decline_cooldown_days`.
- Visits older than `meet.visitors.retention_days` are deleted nightly by the `meet-visits-purge` cron job.

## Paid boosts (ADR-0047)

**Store setup (owner).** One-time consumable products `meet_boost_30`, `meet_boost_45` and
`meet_boost_60` (USD 1.25, 1.45 and 2.00) in Play Console and App Store Connect, and in the
RevenueCat Test Store for debug builds. In RevenueCat: import or create the three products, attach
**no** entitlement, and put them in an offering with the identifier `boosts`, one package each with
the custom identifier equal to the product id. Do not mark them non-consumable. The v2 secret key
needs `customer_information:purchases:read` **and `project_configuration:products:read`** in
addition to the subscription permissions (ADR-0049). The second one is how the server learns a
purchase's store product id. Without it every boost fails the lookup: the webhook answers 500 and
RevenueCat retries, and `boost_sync` answers `ERR_SUBSCRIPTIONS_UNAVAILABLE`. Look for
`revenuecat.webhook` errors with status 403 in the function logs. Nothing is lost. Once the key is
fixed, the next retry or sync credits the purchase once.

A purchase whose product RevenueCat does not know (deleted, or an empty store identifier) logs
`unknown_product` in `revenuecat.webhook.boost` / `meet.boost.synced` results and is not credited.
Check the product in the RevenueCat dashboard.

**"I paid for a boost and nothing happened."**

1. `SELECT status, not_credited_reason, refund_outcome, minutes, created_at
   FROM public.meet_boost_purchases WHERE user_id = '<uuid>' ORDER BY created_at DESC;`
   - `credited`: look at `meet_boosts` for the row (`source = 'purchase'`). It may be queued behind
     a boost already running.
   - `not_credited` / `no_profile`: they bought before having a Meet profile. `not_credited` /
     `sandbox`: `meet.vip.accept_sandbox` was false. Refund through the store; there is no operator
     grant.
   - **Since 2026-12-17** (`20261215120350`, audit M.2) an owed purchase is credited
     automatically by the `meet-owed-boosts` sweep (every minute) once the buyer's profile is
     active, discoverable, not paused, not held and allowed into Meet, or, for `sandbox`, once the
     environment accepts test purchases. Fix the profile (or the switch) and wait a minute; the
     audit row `meet_boost_purchase.credited` with `source` `sweep` or `replay` records it. Refund
     through the store only when the person will not have a visible profile again. A replay of an
     owed purchase now answers `not_credited` truthfully instead of `already_applied`.
   - No row: RevenueCat did not find the purchase. Check unprocessed `revenuecat` events
     (Immediate actions, step 3) and the webhook log line `revenuecat.webhook.purchase_not_found`.
     If every purchase hits it, the store transaction id the webhook sends is not what the
     purchases search matches (ADR-0047, VERIFY-IN-RESEARCH): stop selling (set
     `meet.boost.paid.enabled` to false) and raise it.
2. Resending the event from RevenueCat's dashboard re-reads the purchase; it can never credit twice.

Checks after the deploy that ships `20261215120350`:
`SELECT jobname, schedule FROM cron.job WHERE jobname = 'meet-owed-boosts';` returns one row, and
`SELECT status, not_credited_reason, count(*) FROM public.meet_boost_purchases GROUP BY 1, 2;`
shows owed rows of visible profiles turning `credited` within a minute or two. A purchase stored as
`refunded` still answers `already_applied` on a replay (known, not fixed).

**Sandbox purchases (2026-12-17, audit M.3).** `meet.vip.accept_sandbox` ships `false`; the dev seed
turns it on.
- **Staging** tests with RevenueCat Test Store purchases, which arrive as environment `sandbox`.
  Right after a deploy that applies `20261215120300`, turn the switch on through the audited config
  path (`propose_config_change` / `review_config_change`), or, if that is not possible,
  `UPDATE public.remote_config SET value = 'true'::jsonb WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;`.
  Until then Test Store subscriptions give no perks and Test Store boosts are stored `not_credited`
  (the sweep credits them once the switch is on).
- **Production** leaves it off; check it reads `false`. The `license_tests_passed` readiness item
  needs a license-test window: turn the switch on through an audited change, run the tests, and
  turn it off again **before real sales begin**.
- Whether App Store review purchases arrive as `sandbox` is VERIFY-IN-RESEARCH.

**Refunds.** A store refund arrives as `CANCELLATION`. The server re-reads the purchase and takes
back what is left of the boost; the row's `refund_outcome` says what happened.

**Test on the staging debug build (RevenueCat Test Store).** With `meet.vip` on for the tester and
the `boosts` offering set up: open Meet, tap the rocket, pick a length, buy. Expect the sheet to
close with "Boosted until …" and a `credited` row with the product's minutes. Then check
`webhook_events` for the `NON_RENEWING_PURCHASE` event processed without error. Refund testing
needs a real store sandbox (Play license tester or Apple sandbox), not the Test Store.
