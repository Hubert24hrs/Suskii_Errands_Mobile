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

Meet allowances only (likes, winks). No errand money is involved. The store holds the money and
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

Play Billing only works in a build Google Play delivered, so: upload to internal testing, add the
tester's Google account under License testing in Play Console, install from the Play link, buy.
License-tester renewals are accelerated (a monthly plan renews every few minutes) which exercises
RENEWAL and EXPIRATION events quickly.
