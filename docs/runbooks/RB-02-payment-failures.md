# RB-02 — Payments are failing, or jobs are stuck waiting for one

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | SEV1 if no payment is confirming in a live country; SEV2 if one gateway or method is failing; SEV3 for a single stuck job |
| Last rehearsed | **Not yet.** Rehearse on staging before the first live country (RB-08 gate) |
| Related | ADR-0002 (held, never escrow); money-flows 1a–1d; RB-01, RB-03, RB-04, RB-14; `docs/audit/AUDIT-2026-09-22.md` T.1 |

## What the money is doing at each status

`public.payments.status` is `unpaid → pending → held`, with `failed`, `refunded` and
`partially_refunded` as the ends. The request moves in step (job state machine 7, 8, 9, 10).

| Payment | Request | Money position | Who moves it |
|---|---|---|---|
| `unpaid` | `agreed` | nothing taken | customer calls `start_payment` |
| `pending` | `payment_pending` | customer may have been charged, unconfirmed | gateway webhook |
| `held` | `paid_held` → `assigned` | `held_funds` (posting 1a) | `private.confirm_payment`, webhook only |
| `failed` | back to `agreed` at once; the customer can start another payment | nothing held | gateway webhook, one of our own checks, or the end of the 30 minutes; or money for a provider who may not take work (`provider_unavailable`; it goes back by itself) |

**A client cannot confirm its own payment.** `private.confirm_payment` has no grant to any client
role and `29_payments_test` asserts it. The only doors are `public.gateway_confirm_payment` and
`public.gateway_ingest_webhook`, granted to `service_role` alone because PostgREST cannot reach
`private`.

## Symptoms

- Customers report paying and the job not starting.
- `payment_pending` count climbing; the `payment-ttl` cron (`*/5 * * * *`) expiring more than it
  usually does.
- `get_health()` shows `outbox_stuck` degraded, or `webhook_partition` unhealthy. **It need not be about a
  payment:** on 24 December 2026 one notice for the *email* channel, which nobody sends on production, was
  tried eight times and kept it red until it was closed by hand. Look at `aggregate` and `event_type` of
  the rows with eight attempts first. Since #280 such a notice is skipped instead.
- `get_health()` shows `payment_exceptions` failing with `refunds_failed` or `refunds_held`, or the
  money alarm (`health?scope=money`) shows `refunds_waiting`: a customer is still owed a refund. See
  *A refund the gateway refused* and *A refund whose outcome is unknown* below.
- A customer says a refund never came, and we have it as paid: *Refunds that did not arrive* below.
- Gateway status page, or a spike in `payments.status = 'failed'` for one method or one country.

## Impact

Customers are charged or think they are, and no provider is assigned. This is money and it is
visible, so it is at least SEV2 the moment more than one customer is affected.

## Immediate actions (first 5 minutes)

1. Open the incident (RB-01) and say in the channel which country and which gateway.
2. Establish **whether money is being taken**. A gateway that declines cleanly is an inconvenience;
   a gateway that charges and does not call back is a refund problem in the making.
   ```sql
   SELECT status, count(*), min(created_at), max(created_at)
   FROM public.payments WHERE created_at > now() - interval '2 hours' GROUP BY 1 ORDER BY 2 DESC;
   ```
3. Check the webhook is arriving at all:
   ```sql
   SELECT count(*), max(received_at) FROM public.webhook_events
   WHERE received_at > now() - interval '1 hour';
   ```
   A `max(received_at)` older than a few minutes during trading hours means the webhook is not
   reaching us, and nothing downstream will fix itself.
4. If one payment **method** is failing and others are fine, switch that method off for the country
   (RB-13) rather than declaring a full outage.

**Stop conditions.**

- **Never mark a payment `held` by hand.** It posts to the ledger. If the money genuinely arrived,
  replay the gateway's webhook — that path verifies server-side and is idempotent on the event id.
- **Never edit `ledger.entries`.** The ledger is append-only and `ledger.reconcile()` will find you.
- **Never refund from the gateway console** while the platform thinks funds are held. Use
  `execute_refund` so the books and the gateway agree; a console refund is RB-03 tomorrow.

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Webhooks arriving | `public.webhook_events`, `max(received_at)` | Within minutes during trading hours |
| Duplicate suppression working | `webhook_events` grouped by gateway event id | One row acted on per event; duplicates stored, not re-posted |
| Partitions exist for today | `SELECT * FROM private.partition_health();` | Every partitioned table has a partition covering now and the next month |
| Outbox draining | `SELECT private.outbox_stuck_count();` | Small and falling |
| Worker running | `payments-worker` logs; `outbox-stuck-check` cron every 10 min | Claims and completes; no claim held longer than its lease |
| Gateway itself | Vendor status page and the worker's own error text | — |

**The failure that hides:** audit finding T.1. `webhook_events` is partitioned, and if partition
creation stops, inserts fail and **every payment stops confirming while every other health check
stays green**. `private.partition_health()` exists to make that visible and the `partition-health`
cron runs at 03:19 daily. If you are here and payments stopped for no visible reason, run it first.

## Resolution

**A. The webhook never arrived (gateway-side).**

Usually there is nothing to do: the worker asks the gateway itself. An open payment is asked about every
five minutes. One that ran out is asked about once more within a minute or two, then every fifteen minutes
until it is two hours old and every hour until it is a day old, also when nothing else is happening
(`20261223050000`). If it was paid after all, the errand goes on, or the customer gets the money back when
the errand no longer waits for it. The customer may read "payment expired" first and "paid" a minute
later. What follows is for a payment older than a day, or one that cannot wait.

1. Confirm with the gateway dashboard that the event exists and what it says.
2. Replay it from the gateway's own console. The endpoint verifies the signature over the raw
   body, stores it, de-duplicates across partitions and then verifies server-side, so a replay is
   safe and a duplicate is a no-op.
3. Confirm the request moved:
   ```sql
   SELECT r.status, p.status FROM public.requests r
   JOIN public.payments p ON p.request_id = r.id WHERE r.id = :request_id;
   ```

**B. The webhook arrived and was stored but nothing happened.**

Look for the event and whether it was acted on. If it was stored but not processed, the worker is
the problem, not the gateway — check `payments-worker` logs and whether `private.claim_outbox` is
handing out work. `FOR UPDATE SKIP LOCKED` means a crashed worker leaves a claim behind; the lease
expires and another worker picks it up, so wait one cycle before intervening.

**C. Payments are expiring because customers cannot complete checkout.**

The `payment-ttl` cron returns the request to `agreed` (job machine transition 9), not to
`negotiating` — the accepted offer still stands and the customer may start payment again at the
same price. That is the designed recovery and usually the right one. If checkout itself is broken,
switch the method off (RB-13) so customers stop being sent to a dead page.

**D. Partitions are missing.**

```sql
SELECT private.record_partition_health();
SELECT * FROM private.partition_health();
```
If a partition is genuinely absent, create the next months and then re-drive the stuck webhooks
from the gateway console.

**E. Every webhook from a gateway is refused (`health?scope=security`, check `webhook_secret`).**

The check (`20261219210000`, audit 2026-12-19b S.2) counts, for each gateway, the webhooks
refused since that gateway last had one accepted, over the last 24 hours. It warns at half of
`ops.security_webhook_secret_refusals` and fails at it (default 3; 0 switches it off). The body
names the gateway: `refused_since_accepted`, for example `{"flutterwave": 4}`. One accepted webhook
starts the count again. That is why this check sees a wrong secret on a quiet platform, where
`webhook_signatures` (10 an hour) never would: staging refused every Flutterwave webhook from
2026-12-14, 9 in the whole of 2026-12-19, and nothing alarmed.

1. **Read the gateway's own delivery log first.** In the Flutterwave dashboard, open the webhook
   deliveries for the same hours:
   - our endpoint answered **401** → the secret is wrong. Go to step 2;
   - no failed deliveries → the refusals came from somebody else posting to the route. Anything
     sent to `payments-webhook/<gateway>` that fails verification counts, a probe as much as a
     real webhook, and the function logs `signature_mismatch` for a missing header and a wrong one
     alike. Note it in the incident log. The count clears itself 24 hours after the last refusal,
     or at the next accepted webhook.
2. **Make the secrets match.** Read the secret hash in the dashboard's webhook settings and set the
   same value as the environment's `FLW_SECRET_HASH` (Supabase secrets; never in a file, a chat or
   a ticket). Then redeploy `payments-webhook`: it reads the secret when an instance starts, so a
   warm instance would keep the old value. Change our side rather than the dashboard's, because
   another environment on the same Flutterwave account may depend on the dashboard's value.
3. **Re-drive what was refused.** Charges were not lost, because every charge is verified with the
   gateway directly. A payout whose first answer was lost can only be settled by its webhook.
   Flutterwave retries anything that is not 2xx, so most events come back on their own once the
   secret matches; replay from the gateway's console any that ran out of retries, as in A. The
   endpoint de-duplicates, so a replay is safe. Then check the payouts RB-04 lists as waiting.
   The mechanics of a refusal are under *Every webhook failing the signature*, below.
4. The check reads `ok` at the next accepted webhook. On a quiet environment a test-mode payment
   produces one: confirm a row in `public.webhook_events` for that gateway with `signature_valid`.

## Backout

Nothing here changes schema or code, so there is little to back out. If a feature flag was flipped
to disable a method, flip it back (RB-13) once the gateway confirms recovery, and watch the first
ten payments individually before declaring it over.

## Communication

- **Customers with money taken and no provider:** tell them the same day, say the money is held and
  not lost, and give the refund timeline. Do not wait for the incident to close.
- **Providers who were assigned and then unassigned:** they gave up other work. Say so plainly.
- **Finance:** any manual gateway action at all, immediately, or RB-03 fires tomorrow morning and
  nobody knows why.
- **Regulator:** only if personal data was exposed (RB-07). A payment outage on its own is not a
  breach.

## After the incident

- Timeline within 24 h, including how long money sat charged-but-unconfirmed.
- If any payment was resolved by hand, file the reconciliation follow-up **before** closing.
- If `partition_health` was the cause, ask why the alert did not fire first and tune it.
- Add the gateway's failure mode to the table above; the second time is meant to be faster.


## Flutterwave (ADR-0034, 2026-12-05)

- **The chain.** `start_payment` → `payments-client` `checkout` (or the worker) creates the hosted
  page with `tx_ref = suskii-<payment id>` → the customer pays → `payments-webhook/flutterwave`
  checks `verif-hash`, stores the raw event, de-duplicates on `event:data.id:status`, then asks about
  the transaction the webhook names (`GET /v3/transactions/{id}/verify`) and hands **the verified
  amount and currency** to `gateway_capture_payment`. On return the app calls `payments-client`
  `verify`, and the worker asks about every pending payment every five minutes, both by our reference
  (`verify_by_reference`), so no single path has to work.
- **A declined card, then a paid retry (2026-12-17, audit A.4, `20261215120400` +
  `20261215120410`).** Flutterwave's hosted checkout stays open after a decline so the customer can
  try again [V: developer.flutterwave.com/docs/collections-inflow/flutterwave-standard, read
  2026-12-16], and the retry carries the same `tx_ref` [V, seen in test mode 2026-12-25]. The decline's
  webhook fails our attempt
  (job back to `agreed`), so the success that follows reaches a payment that is no longer pending.
  Now:
  - `payments-webhook` verifies the transaction the webhook names (`GET /v3/transactions/{id}/verify`,
    the id must be 1 to 20 digits) and falls back to `verify_by_reference` only without one. The
    reference lookup gave the paid attempt in every order tried in test mode on 2026-12-25 (ADR-0068);
    Flutterwave does not document it. `tx_ref`, amount and currency are still checked.
  - **A charge reported as paid whose lookup gets no answer, or one that still says "pending", stays
    open** (`processed_at` NULL) and is answered 500, so that Flutterwave sends it again (since
    2026-12-25; before, it was closed). That needs its retries: *Settings*, *Webhooks* in its dashboard,
    every box ticked (the owner looked in live mode on 2026-12-25: all are). Then it tries three more
    times, 30 minutes apart. When they have run out, resend it from the dashboard. **No alarm says that
    they have run out.** This lists them; each row is a payment at Flutterwave that we never finished
    checking, and no row is the normal answer:

    ```sql
    SELECT w.received_at, w.attempts, split_part(w.gateway_event_id, ':', 2) AS flutterwave_transaction
    FROM public.webhook_events w
    WHERE w.gateway = 'flutterwave' AND w.signature_valid AND w.processed_at IS NULL
      AND w.gateway_event_id LIKE 'charge.completed:%:successful'
      AND w.received_at < now() - interval '2 hours'
      AND NOT EXISTS (SELECT 1 FROM public.payments p
                      WHERE p.gateway = w.gateway
                        AND p.gateway_charge_id = split_part(w.gateway_event_id, ':', 2));
    ```
  - A verified success on a `failed` or `expired` payment **funds the job** when the request is
    still `agreed` and waiting for exactly that payment (same terms and currency, payer is the
    customer, no promo, not direct payment, no other job payment open or paid). The job event is
    `payment_paid_after_failure`, then the ordinary capture.
  - Otherwise it is **refunded in full** automatically (refund reason `paid_after_close`, the
    customer notified with `reason_key` `paid_after_close`), the 5% service charge included, which
    is a carve-out awaiting the owner (OPEN-DECISIONS, note under OD-67).
  - Money that arrives for an **open** payment while the provider may not take work (suspended, not
    verified any more, or in a suspended business) ends the payment with the first message: `failed`,
    `failed_reason_key` `provider_unavailable`, the request `agreed`, and the same full refund. Nothing
    to do, unless finance has a `late_capture` case for it. Before you return money by hand for such a
    case, look at the payment: if it is `held`, the errand is paid for and nothing goes back.
    The customer's payment page says "Your money is on its way back" (the website, and the app from
    1.7; 1.6.1 and older say "Payment failed" and to ask support before paying again).
  - Reconcile also asks about a `failed` payment with no charge seen and no refund, for one day:
    every 15 minutes for the first 2 hours, then hourly (about 30 lookups at most).
  - `gateway_capture_payment` can now answer `refunded` and `already_refunded` as well as `held`,
    `already_held` and `exception:*`.
  - After a change to `_shared/payments`, `payments-client`, `payments-webhook` and `payments-worker`
    must all be deployed. The deploy workflow sends every function; only a deploy by hand can leave one
    behind.
- **"The customer paid and the job still says waiting."** Look in `public.payment_exceptions` first:
  a short payment, a wrong currency, an unknown reference or a payment after the attempt expired is
  recorded there and **not** held, on purpose (since 2026-12-17 a paid-after-close success is funded
  or refunded automatically instead; see the next item). Then `webhook_events` for the `tx_ref`: an event with
  `processed_at` NULL failed on our side and will be processed on Flutterwave's retry.
- **Two webhook shapes (2026-12-11).** Some accounts still send charges flat: `txRef`, `appfee` and
  `"event.type"` at the top level, no `event`/`data`. Faberon's test account does. Before #184 the
  adapter read only v3, so such an event was stored with a valid signature and never processed
  (`processed_at` NULL, `no_event_id` in the function log). Both shapes now read as
  `charge.completed` with the same event id. A card payment confirmed anyway through `verify` on
  return; a payment that settles after the app closes would not have.
- **Card checkout opens on bank transfer.** The dashboard's Business preference → Payment methods
  "preferred payment methods" overrides the `payment_options` we send. It is disabled on Faberon in
  Test mode (2026-12-11) and in Live mode (2026-12-22): each mode has its own switch. If it comes
  back, disable it again.
- **A customer wants to pay another way.** Suskii allows one open payment for an errand, so there is no
  second one to start. After bank transfer, USSD or mobile money: open the checkout again and tap *Change
  payment method* on its page. From a bank transfer that leads to card and USSD, from mobile money and
  from USSD to card. After a card it leads to USSD in Nigeria and is missing in Rwanda: they wait until
  the payment has failed or its 30 minutes are over, and choose again. When the other ways are grey, a
  transfer or a USSD code is under way on that page: leave it and open the checkout again. *Cancel* on
  Flutterwave's page does not close our payment.
- **Whoever has already sent the money must not pay again.** One page can be paid twice (seen in test
  mode, ADR-0068). The first is booked. The second is not paid back by itself: it stands in the console
  under *Finance*, *Payment exceptions* as a late capture, and finance returns it at Flutterwave (RB-03,
  case 2). After an hour it sounds the money alarm, and RB-01 has the daily look there. Build 40 and the website after its next deploy say it on the
  payment page and on every failed payment. **Version 1.6.0 does not**: it offers the other ways as soon as
  the server does, and warns only when the time ran out. So say it to everybody who writes that a payment is
  still waiting or was declined.
- **A partial refund is refused.** The dashboard has its own switch for them, *Allow partial refunds*
  (Business preference). It was off in Live mode and is on since 2026-12-22. A refund less than the
  whole payment is what a dispute with a split, and unspent goods money, need.
- **Every webhook failing the signature.** `FLW_SECRET_HASH` does not match the dashboard's secret
  hash. Since 2026-12-18 (ADR-0053) a refused event is answered 401 and **not stored**; the function
  logs `payments.webhook.signature_invalid` with only the gateway, the body's length and its
  SHA-256, and counts it per gateway per quarter hour (`gateway_note_invalid_webhook`). Flutterwave
  retries anything that is not 2xx, so fix the secret and the events come back on their own; replay
  from the dashboard any that ran out of retries. Since 2026-12-19 `health?scope=security` fails on
  this within a day, at three refusals with none accepted since (`webhook_secret`, Resolution E).
- **What a stored event holds (ADR-0053).** The event type, the transaction's id and references,
  status, amount, currency, fees and `_raw_sha256`, the hash of the exact body received. No customer
  or card details. To see the rest, ask Flutterwave for the transaction (`verifyCharge` /
  `verifyTransfer`, or the dashboard); to prove a resent body is the one received, compare its
  SHA-256 with `_raw_sha256`.
- **A body over 64 KiB is answered 413** and never read further. Nothing a gateway sends is near that.
- **Secrets.** `FLW_SECRET_KEY`, `FLW_SECRET_HASH` via `supabase secrets set`; never in an app or a
  file. A live key is refused without `FLW_ALLOW_LIVE=true`.
- **Putting a project in test mode.** `python supabase/tools/set_flutterwave_keys.py <project-ref>`
  asks for the TEST secret key with hidden input and refuses a live one, checks it with Flutterwave
  over HTTPS, makes a webhook secret hash (or takes the one already on the dashboard), and sets both
  secrets through a private temporary file; nothing is printed. Then, on the dashboard in test mode,
  Settings → Webhooks: URL `https://<ref>.supabase.co/functions/v1/payments-webhook/flutterwave` and
  the hash. A country only routes to Flutterwave once its pack's `payment_providers` and
  `payout_providers` name `flutterwave`.
- **Putting production in live mode.** Only the owner does this, after Flutterwave has approved the
  business for live payments. `python supabase/tools/set_flutterwave_live_keys.py <project-ref>`
  sets `FLW_SECRET_KEY`, `FLW_SECRET_HASH` and `FLW_ALLOW_LIVE=true` together, through a private
  temporary file; nothing is printed. It stops before asking for a key unless the project is the one
  GitHub's `production` environment deploys to, production has been deployed there (the project has
  `SUSKII_ENV`), and it carries no `FLW_ALLOW_TEST_IN_PRODUCTION`. Then the owner types the project
  ref again and `GO LIVE`, and pastes the LIVE secret key with hidden input. A test key is refused,
  and so is a key Flutterwave refuses; a key that could not be checked needs a typed `CONTINUE`.
  Afterwards, on the dashboard in live mode, Settings → Webhooks: the same URL and the hash. Removing
  `FLW_ALLOW_LIVE` later does not go back to test mode: `registry.ts` then refuses the live key
  when a function starts, so `payments-client`, `payments-webhook` and `payments-worker` all fail
  until a key they accept is set.

## Staging end to end (2026-12-06)

The owner's phone as the customer (staging build, Nigeria) and the PC as the provider, through the
console provider, which stands in for the card network on staging: request, an offer of ₦5,000,
counters to ₦4,000 and ₦4,500, accept, pay → **held**, on the way, arrived, PIN, proof, done, the
customer confirms ("releases the held payment") and rates. Earnings ₦4,050 after the 10%
commission; withdrawal of ₦4,050 auto-approved under the single-approver limit, paid out by the
hourly dispatch (since ADR-0042, 2026-12-08, an approved withdrawal is dispatched at once; see
RB-04), payout `succeeded`, withdrawal `paid`. **Flutterwave test mode is not yet run**:
it waits for the test secret key; then repeat the pay and withdraw steps after the helper above.

## Staging in Flutterwave test mode (2026-12-07)

The test secret key and the webhook hash were set with the helper above, and Nigeria's staging
`payment_providers` is `["flutterwave"]`. The same errand as the day before, a ₦5,000 job: the
payment opened Flutterwave's hosted page (in test mode it lives on
`checkout-v2.dev-flutterwave.com` and says every transaction is mocked), a mocked bank transfer
completed by itself, the `charge.completed` webhook arrived with a valid `verif-hash`, was stored,
verified by reference and **held** within seconds. Then on the way, arrived, PIN, proof, the
customer's confirmation and rating, and earnings of ₦4,500 after the 10% commission. A second
"finish" from the provider was refused, as it should be. The withdrawal is RB-04's: Flutterwave
refused the transfer because staging's address is not whitelisted (ADR-0039).

What the run found, and what changed:

- **The return page did not exist.** Flutterwave sends the customer back to
  `PUBLIC_SITE_URL/pay/return`, and the marketing site answered 404. It now has that page, which
  says the server is confirming the payment (it never says the payment succeeded: the query string
  is the gateway's and proves nothing) and offers the customer web app's own return page to people
  who paid on the website. Live once the marketing site is deployed with PR #158.
- **Bank transfer and USSD were dead ends** in the app and on the web. Both waited for a USSD code
  or a transfer reference that the backend never sends (CR-20260923-02), so a customer who picked
  either could not pay. Every method now opens Flutterwave's page, where the customer can pay by
  bank transfer, card, USSD or bank.
- **`payment_options` did nothing on this account** until its own "preferred payment methods" were
  switched off (12-11 in test mode, 12-22 in live mode; *Card checkout opens on bank transfer*, above).
  Since then the page follows our list in test mode. In live mode the switch is off too, but no live page
  has shown it yet: a card page in Nigeria that opens on Card would. `payments.method` still records what
  the customer chose first and nothing more: they can change on the page (ADR-0068). Flutterwave's
  dashboard says what was actually used, and so does its answer about the transaction (`payment_type`);
  we do not keep it (ADR-0053).
- **A second checkout page per payment.** The app asks `payments-client` for the page as soon as the
  payment starts, and the worker then made another for the same payment. The worker now skips a
  payment that already has a page or is no longer pending. Both pages carried the same `tx_ref`.
  Whether both could have been paid is not documented, so a payment gets one page only.
- **Stale events.** Sixteen `payment.requested` events from 2026-12-05 had used up their attempts on
  payments that were no longer pending, and held `outbox_stuck` (and so the health check) red. They
  were closed with `private.fail_outbox(id, 'payment_not_pending (stale test event, closed
  2026-12-07)', false)`; the worker change above stops new ones.

Still not run in test mode (as of 2026-12-07): a card payment with 3-D Secure or OTP, a payment
that fails, an expired checkout, a refund through `POST /v3/transactions/:id/refund`, and anything
in Rwanda.

## Card with PIN and OTP, phone as customer (2026-12-08)

The whole errand on staging with the phone as the customer and the PC as the provider: a request,
an offer of ₦5,000, counters at ₦4,000 and ₦4,500, accepted; ₦4,725 charged (the ₦4,500 price and
the 5% platform service charge of ₦225, ADR-0040), paid with Flutterwave's published test
Mastercard, its PIN and its OTP, and **held**. Then on the way, arrived, the six-digit handover PIN,
proof, finished, confirmed and rated; earnings recognised at ₦4,050 after the 10% commission; a
₦4,050 withdrawal paid through the console payout provider, leaving a balance of 0. A provider
reading the customer's `payments` rows gets none. That ticks **a card payment with OTP** off the
list above; failure, expiry, refunds and Rwanda remain.

What the run found:

- **The gateway's page ran off the side of the phone.** Opened in Chrome, Flutterwave's page was
  laid out wider than the screen: the amount in its header ("NGN 4,7…"), the end of its test-mode
  banner, its Cancel link and the fourth PIN box were cut off, with no way to scroll to them. The
  app now opens the hosted page in its own view (`checkout_webview_page.dart`): text at 100%
  whatever the phone's font setting, the page fitted to the screen's width, the host and a padlock
  in the bar, "Open in browser" kept as the way out. Only https loads; `tel:` goes to the dialler
  for USSD codes; every other scheme is refused. When Flutterwave sends the customer to our
  `/pay/return` the view closes and the app asks the server, so **the return page's 404 no longer
  reaches app customers**; it still reaches website customers until PR #158's marketing deploy.
- **Flutterwave's session is shorter than ours.** The hosted page counts down 15 minutes; our
  `payment_ttl_minutes` is 30. A customer who lets the page lapse sees Flutterwave's expiry while the
  app still shows time left. "Open secure checkout" fetches the page again and recovered it here.
  The lifetime can be set per checkout (`configurations.session_duration`, in the documentation, not
  tried). It is left alone on purpose (ADR-0068).
- **A transient DNS failure for `ravesandboxapi.flutterwave.com`** on the phone at the OTP step
  left a blank page; reloading did not help, a fresh checkout from the app did. External, and the
  in-app view now shows "The payment page didn't load" with Try again and Open in browser.
- **The six-digit handover PIN wrapped onto two lines** on the customer's request page, so it read
  as two numbers. It now scales down on one line.
- **The customer could not see the proof before confirming**, which the PRD's customer story
  requires. The request page now shows each proof with the server's receipt time, full screen on
  tap, read through the authenticated storage endpoint.
- The request stayed `settlement_pending` after the withdrawal, and that is by design: the hourly
  `payout-settled-jobs` sweep (minute 29) found the earnings already withdrawn and moved it to
  `settled` at 12:29 UTC with reason `paid_by_withdrawal`. Nothing to fix.

**Chargebacks that need a person (2026-12-08, `20261208120500`).** `record_chargeback` now refuses with
`ERR_CHARGEBACK_NEEDS_REVIEW` when the hold was already released by a dispute decision or a
cancellation (even one whose refund failed): posting it would release held funds twice. The webhook then
fails and the gateway retries until someone settles it by hand, as for float jobs and already-refunded
payments. A chargeback on a **tip** is now posted (posting 2 reversed from the ledger).

**Update 2026-12-18 (`20261218200000`, ADR-0055).** Such a chargeback no longer fails the webhook:
`gateway_record_chargeback` records it as a `chargeback_needs_review` payment exception and
answers the gateway, so it appears in the console's exceptions list instead of in the retries.

## Chargebacks and jobs the sweeps hold (2026-12-18, ADR-0055)

The kinds `payout_held` and `payout_paid_after_end` are about payouts: RB-04, *Payout held for staff* and
*A payout paid after it had ended*. Do not close the second one before the payout is booked.

Four exception kinds, all in the console's payment exceptions list (finance and super admin):

- **`chargeback_contest`**: one for every chargeback the books took, held or settled, job or tip,
  under the gateway's reference. Contest it at the gateway with the job record (proofs, PINs,
  chat, location trail). If the money was still held, the job is already `refunded` and the
  provider was told to stop. If the chargeback is won, record what the gateway returned in the
  resolution note: paying the provider after a win is not built yet, so it is a manual decision.
- **`chargeback_needs_review`**: a chargeback the books refused (the payment was already
  refunded, a dispute decision or cancellation had released the hold, the job carried goods
  money, a tip was never captured, or the payment never funded the job: an attempt that had
  already failed when the gateway took the money). Nothing was posted. Decide which repayment to unwind with
  finance's lead, post an `adjustment` if one is needed, then resolve the row. Post an adjustment
  that takes earnings back from the provider **against the job** (the request id), so the
  withdrawal hold below drops by what it takes back; one posted without it is held twice
  until the row is resolved (ADR-0060). Only a take-back lowers the hold: if you give money
  back to the provider against the job, resolve the row at the same time. If you took the
  earnings back and the job's payout still waits to be sent by hand, end that payout too (RB-04,
  *A payout that stays on hold for good*). If the gateway reports the chargeback again, the same
  row opens again. **If the job is still in a working state** (a job
  with goods money is the usual case), contact the provider first, before they buy anything: the
  customer's payment is gone, and the job has not stopped on its own. While the row is open,
  neither hourly run pays out on that job: no goods money is released and no earnings are
  recognised. Resolve it only once the money is settled one way or the other, because the next
  run then settles the job as usual; if the provider is not to be paid, leave the row open for
  now. Since 2026-12-19 (`20261219170000`) three more paths wait while the row is open: neither
  side can cancel the job (`ERR_JOB_NOT_CANCELLABLE`, "the payment is under review"), a dispute
  officer cannot decide a dispute on it (`ERR_CHARGEBACK_NEEDS_REVIEW`), and the settled-job
  payout run skips it. So a row left open also holds those up: resolve it as soon as the money is
  settled. If the gateway later reports a success for a payment with a chargeback recorded, it
  arrives as a `late_capture` with `reason: charged_back`. It is neither refunded nor used to fund
  the job, so decide it together with the chargeback. One path is not held: a customer who
  approves the receipt themselves still releases the goods money, so check whether a receipt is
  waiting (audit 2026-12-19 A.7). **Since 2026-12-19 (`20261219190000`, OD-78) the job's share is
  also held from withdrawal while the row is open**: the provider's available balance leaves it
  out, a withdrawal that reaches into it is refused with `ERR_INSUFFICIENT_BALANCE`, and the
  payout run leaves the provider's other jobs waiting when the hold is all that is left, rather
  than marking them paid by a withdrawal. A provider who withdrew before the chargeback arrived
  stands below zero by that share and can withdraw nothing until the row is resolved; the app
  shows nothing to withdraw. If they ask why, the answer is that a payment on one of their jobs
  is being reviewed with the bank. **Since `20261219200000` (audit 2026-12-19b):**
  - A withdrawal that was already waiting for an approver when the row opened cannot be approved
    while the hold reaches into it. The console says part of the balance is held while finance
    reviews a chargeback (`ERR_INSUFFICIENT_BALANCE`). Reject it, or approve it once the row is
    resolved.
  - **After booking a chargeback, check the provider's waiting withdrawals before approving them**
    (audit 2026-12-19b, A.10). The booking takes the job's share back and the hold ends, so
    approval no longer stops a withdrawal the balance does not cover. Reject one the provider's
    available balance no longer covers.
  - Choose *Other* as the reason when rejecting for either (2026-12-22): the provider's wallet now
    gives the reason that was chosen, and the other three say something is wrong with the provider
    or their account. RB-04 has the rest.
  - A chargeback on a **tip** on the same job no longer lowers the hold: it takes back the tip,
    not the job's earnings.
  - The payout run leaves a job waiting only when that job has something to pay and a hold is
    what stops it. A job with nothing to pay settles as usual.

  **Since `20261219220000` (audit 2026-12-19b, A.6 to A.9):**
  - **No refund on the job is sent while the row is open**, and none on a payment whose
    chargeback is booked, ever. The worker logs `payments.worker.refund_held_for_chargeback` and
    stops the event (its `last_error` is `ERR_CHARGEBACK_NEEDS_REVIEW`); it does not retry. The
    refund stays `pending`. Until the worker carrying this change is deployed, the old one retries
    such an event eight times and leaves it stuck (`outbox_stuck`); it does not send it either.
  - **Before resolving the row, list the job's pending refunds:**
    `SELECT id, payment_id, amount_minor, reason_code FROM public.refunds WHERE request_id = '<request id>' AND status = 'pending';`
    For each one, decide:
    - **The customer's bank has repaid them:** the refund must not go. Fail it with
      `gateway_fail_refund('<refund id>', 'charged_back')` as the service role, then settle the
      books as above.
    - **The refund is still owed** (the bank reversed its chargeback, say): resolve the row, then
      send it with `private.send_refund_again` ("A refund the gateway refused", below). It refuses
      while the row is open.
  - A refund on a payment whose chargeback is **booked** never goes. Finance sees the booking as
    its `chargeback_contest` row. Fail any pending refund on that payment as above.
  - `gateway_confirm_payment` now refuses a payment with a chargeback recorded, as
    `capture_payment` already did. Nothing calls it today.
  - The same exception reported again with a **different `reason`** now replaces the detail,
    keeping the old one as `previous_reason`. If the row was resolved, it opens again, with
    `reopened_at` and `previous_resolution`. A report that repeats, names no reason, or only
    changes the payment's `status` leaves the row alone.
- **`earnings_recognise_failed`**: a confirmed job whose earnings could not be recognised, with
  the error in `detail.reason_key`; the reference is the request id. The hourly sweep skips it
  while the row is open. Fix the cause, then resolve the row: the next sweep (minute 23) tries
  once more, and a second failure opens the same row.
- **`float_release_failed`**: the same for the goods-money sweep (minute 37).

A failure that passes on its own is not held: goods money not released yet, a top-up waiting
for the customer, or a lock or deadlock. Each new row also records a `payment_exception` health
check at `warn`; nothing pages.

## Stalled paid jobs (2026-12-19, ADR-0056)

The alert *suskii-prod: money alarm* (`health?scope=money`) with `checks.stalled_paid_jobs` failing
means at least one job has its customer's money held and has not changed status for 48 hours: it is
`paid_held`, `assigned`, `en_route`, `arrived` or `in_progress` and nobody has moved it. Its booked
time counts as a change, so an errand paid days ahead starts its clock when it is due, and so does
a check recorded by support. Nothing else does: a customer opening their PIN screen is not
progress. A job whose chargeback is under review (`chargeback_needs_review`, above) is not counted.
The alert is a count and names no job; it stays open until every stalled job has had one of the two
decisions below.

**The list.** Console → Jobs, "Paid jobs that have stopped moving" (`staff_stalled_jobs`),
longest-stalled first, inside your countries: support agents, dispute officers, country admins and
super admins. For each job, read its history and chat, then call the provider and then the
customer. *Show the provider's number* and *Show the customer's number* give what each typed when
they signed up, to support agents and super admins only, and only while the job stands still or its
chargeback is under review; each look is written to the audit log (`staff_job_contact`). Each card
has two notes, for two different readers: the first is for staff only, the second becomes the dispute's description, which
both sides read.

- **It is moving after all** (rebooked, waiting for a part, the provider forgot to update the
  app): record a check with a note of what you were told (`staff_check_stalled_job`). The clock
  restarts, and the job comes back in 48 hours if its status still has not changed. A job you
  already know will be long can be checked before it alarms.
- **It is not moving**: open a review (`staff_open_dispute`) with a note of what you found. The
  job moves to `disputed`, both sides are told, and it joins the dispute queue. A dispute officer
  or super admin is taken to the new review; a support agent stays on the list, because they
  cannot read disputes. **Opening one cannot be undone today.** `withdraw_dispute` would put the
  job back where it stopped, but for staff it needs a live staff session. The console has no
  button for it yet (HANDOFF lists one), and the SQL editor has no staff session. A review opened
  by mistake is therefore decided by an officer like any other, so open one only after speaking
  to both sides.

**Dispute officers.** A review opened by support (reason `stalled_job`) is decided like any
dispute, by somebody other than the person who opened it: since 2026-12-19 (OD-77, ADR-0060)
`resolve_dispute` refuses the opener with "you opened this review: another officer decides it",
super admins included. With one officer on shift, a review they opened waits for a second person;
the opener can still withdraw it. The decision is the one for any dispute: the money back to the
customer, in full or in part, when the work was not done, or released to the provider when it
was and the app was simply never updated, with the finding of fault (ADR-0054). An open `chargeback_needs_review` on the job means the customer's bank has
already given the money back, and a refund would pay them twice: since 2026-12-19 the decision is
refused with `ERR_CHARGEBACK_NEEDS_REVIEW` until finance has resolved that row, so ask finance to
settle the chargeback first.

**Until the console with the screen is deployed** (built on branch `fix/app-findings-2026-12-19`),
read the list as the database owner in the SQL editor:

```sql
select * from private.stalled_paid_jobs(private.stalled_job_hours());
```

The check and the review need a staff session, so the SQL editor cannot record either. Call both
sides as above; when a job needs a decision, ask the customer to open a dispute from the job
screen. For a job that is legitimately long, raise `ops.stalled_job_hours` (0 turns the check
off) and write down why in the incident log, because an open alert cannot page again. Turning it
off also stops staff opening reviews, because `staff_open_dispute` accepts only a job the check
lists (audit 2026-12-19 B.3): raise the hours rather than setting 0 while a review may be needed.

**Switching it on** (RB-14), in this order: deploy the `health` function with the `money` scope;
wait until the console with the stalled-jobs screen, and the stuck-payouts screen that shares the
alert (RB-04, ADR-0057), is deployed; then apply the infrastructure. Applied before the function, the new uptime
check gets a 400 and alerts at once. Applied before the screen, nobody can record a check or open a
review, so the alert stays open (only `ops.stalled_job_hours` = 0 closes it) and a new stall cannot
page. On staging, the jobs left over from end-to-end runs will trip it the day it goes live;
working through them is a fair rehearsal of this section.

## Disputes: evidence, the decision and the overdue alarm (2026-12-19, ADR-0058)

**What each side can do.** From the moment a dispute opens, the customer and the provider each have
48 hours (`dispute.evidence_hours`) to add photos and statements from the dispute screen. Each side
sees only what it filed; the other side is told that something was added and how many items there
are, never what. A side that has filed nothing is reminded when a day is left. After the window
nothing more can be added unless an officer asks.

**Deciding.** Console → disputes, oldest deadline first, inside your countries. You cannot open the
case file of, or decide, a dispute about a job you were on. Open the case and read, in this order:

1. **The facts the platform recorded** (`dispute_case_facts`): when the job was booked, started,
   marked done and confirmed, and how late the provider arrived; each proof photo and how far from
   the address it was taken; the closest the location trail came to the drop-off (samples the phone
   flagged as mocked are counted and never used); how much each side wrote in the chat; calls; the
   goods money and its receipts.
2. **The evidence** (`dispute_evidence_list`): both sides' photos and statements, opened from the
   bucket each row names. A photo's date is not proof of when it was taken: the apps strip the
   metadata, so weigh it against the record above.
3. **The record** (`dispute_party_history`): how many jobs each side has completed and how many
   disputes they opened, faced and were found at fault in. A pattern is a reason to look harder,
   never a finding on its own.

If something is missing, **ask for it** (`request_dispute_info`): name the side and what you need.
That side alone gets a day (`dispute.info_request_hours`) and a notification; the other side's
window is untouched.

Then decide with `resolve_dispute`: the money back to the customer in full, part of it when the
work was half done, or released to the provider, with the finding of fault (ADR-0054), which decides
the service charge. Write **two texts**: your own note (required), which only dispute staff ever
read, and the reason the parties read (optional; without one they see a stock sentence for the
decision). Never put in the parties' reason anything one side filed that the other did not see.
Before refunding, check the job's payment exceptions as in *Stalled paid jobs* above.

**After a part refund** the job's own figures change to what was paid: the provider's earnings,
home screen and payout show their share of the half kept, and the payout is that share. A provider
who asks why their job shows less than the offer they made is looking at the decision; the
dispute screen shows what they received.

**The overdue alarm.** *suskii-prod: money alarm* with `checks.overdue_disputes` failing means a
dispute is still open or under review more than an hour (`ops.overdue_dispute_hours`) past its
deadline: the 72-hour SLA, or the end of a side's evidence window if that is later, because an
officer who asked for more is waiting for an answer, not late. The money on the job stays held
until somebody decides, which is why it is a money alarm. It names no dispute: open the queue,
which lists them oldest deadline first, and decide them. A decision or a withdrawal clears it. If
nobody can decide in time (no officer for that country), raise `ops.overdue_dispute_hours` and write
down why in the incident log, because an open alert cannot page again; 0 turns the check off.

```sql
select * from private.overdue_disputes(private.overdue_dispute_hours());
```

**Retention.** Evidence and information requests are erased 180 days after the dispute ends
(`dispute.evidence_retention_days`, OD-76), by a nightly job and the storage worker. The decision,
both texts and the money postings stay. A court order or a regulator's request to keep a case's
evidence longer: raise the setting before the date, and write down which case and why.

## A refund the gateway refused (2026-12-22)

A refund that was refused is a customer who is still owed money. Which alarm says so depends on
whether it can still go by itself.

**It waits and is tried again:** `health?scope=money`, check `refunds_waiting`. Nothing was sent,
so the refund stays `pending` and is tried every hour for five days (after too many requests,
every ten minutes). There is nothing to press: fix the cause and the next try goes.

| `by_reason` | What to fix | The check |
|---|---|---|
| `gateway_insufficient_balance` | Flutterwave takes refunds from the balance in that currency, collected or available, and it is too low. It fills as customers pay. To top it up: RB-04, *The balance is too low* | warns at once, fails after `payout_balance_wait_alarm_hours` (remote_config, default 24; 0 = at once) |
| `gateway_http_429` | Too many requests. Nothing, unless it stays | the same |
| `gateway_not_enabled` | Refunds are not enabled on the Flutterwave account | fails at once |
| `gateway_ip_not_allowed` | The relay's address is missing from the whitelist (RB-04, *Flutterwave*) | fails at once |
| `gateway_http_401` | The secret key is wrong or was changed | fails at once |

Once it is fixed, the database owner can bring the next try forward to the next minute:

```sql
update private.outbox set not_before = null
where event_type = 'refund.requested' and dispatched_at is null and not_before is not null;
```

**It was refused for good, or still after five days:** the health check `payment_exceptions` fails
with `refunds_failed`, and the console lists a payment problem `refund_failed` with the refund, the
charge and the reason. The refund is `failed`. Nothing was posted, so the books still owe it.

1. Read `detail.reason`, and `detail.why` where there is one. `ERR_REFUND_NOT_FOUND`: the payment has
   no charge on a gateway. `ERR_NO_PROVIDER_CONFIGURED`: the payment's gateway is not set up on this
   environment. Anything else is Flutterwave's answer.
2. In the Flutterwave dashboard, open the charge (`detail.charge_id`) and look at its refunds.
3. **The money went back after all** (the amount matches): record it, then resolve the problem in the
   console with what you saw.
   ```sql
   begin;
   update public.refunds set status = 'pending' where id = '<refund id>' and status = 'failed';
   select public.gateway_execute_refund('<refund id>', '<Flutterwave refund id>');
   commit;
   ```
4. **It did not, and the cause is fixed:** send it again. This also closes the problem, and a refund
   that is refused again opens it again.
   ```sql
   select private.send_refund_again('<refund id>', '<what you saw and fixed>');
   ```
   It refuses a refund that is paid, one a worker may still be sending, and one whose chargeback is
   under review or booked. **Never write the event by hand:** the function's checks are what stops a
   customer being paid twice.
5. **The gateway cannot do it at all:** the customer has to be paid from the company's own bank
   account. Agree it with finance's lead, pay, record it as in step 3 with the bank's reference in
   place of Flutterwave's, and in the same transaction move the amount to the account it left:
   ```sql
   select ledger.post('adjustment', r.currency, 'refund-by-bank:' || r.id, jsonb_build_array(
            jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                               'amount_minor', r.amount_minor),
            jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_bank',
                               'amount_minor', -r.amount_minor)), r.request_id)
   from public.refunds r where r.id = '<refund id>';
   ```

Resolving the problem in the console without one of these quiets the alarm and leaves the customer
unpaid. The refunds that are still owed, whatever their problem says:

```sql
select r.id, r.status, r.amount_minor, r.currency, r.reason_code, r.created_at
from public.refunds r where r.status in ('failed', 'pending') order by r.created_at;
```

## A refund our relay refused (2026-12-17)

Found in the staging end-to-end run: the relay image still running predated the refund path
(ADR-0039 note, 2026-12-17), so `POST /v3/transactions/:id/refund` got the relay's own
`404 relay_path_not_allowed`. The worker read that as Flutterwave refusing and recorded the refund
**failed**, and nothing retried a failed refund, so the customer's ₦400 of unspent goods money
stopped there.

Now a `relay_*` answer becomes `gateway_relay_*` and the worker **retries** it instead: Flutterwave
never saw the call, so nothing was refunded and nothing was refused. The refund stays `pending`
and goes through once the relay image is redeployed: run `services-flw-relay` for the
environment, then roll the printed digest out with
`gcloud run services update flw-relay --project <project> --region europe-west2 --image <digest>` (RB-04 explains why
`infra-deploy` does not). Look for `payments.worker.refund_relay_refused` in the worker logs.

It retries once a minute, eight times, and is then stuck (`outbox_stuck`). After the redeploy, send
it with `private.send_refund_again` (the section above), as also a refund recorded `failed` this way.
A failed refund posted nothing, so the ledger still owes it and nothing else changes. The one on
staging was sent again by hand on 2026-12-17 and settled within a minute.

## A refund whose outcome is unknown (2026-12-17, audit P.1)

A refund call that times out, or loses its connection after the relay forwarded it, may still have
been paid by Flutterwave. So may one that is answered with an error on Flutterwave's side (HTTP 5xx,
`gateway_http_502` for example) or with something nobody can read; until 2026-12-22 those counted as
refused. A refund carries **no idempotency key**, so sending it again could refund the customer twice.
The worker therefore sends a refund **once**. If no clear answer comes back, it:
- leaves the refund `pending`, because the books still owe it;
- records the payment exception `refund_outcome_unknown`, with the refund id, the charge id and
  the charge reference in `detail`, which fails the `payment_exceptions` health check
  (`refunds_held`);
- logs `payments.worker.refund_outcome_unknown`;
- stops.

To clear one:
1. In the Flutterwave dashboard, open the charge (`detail.charge_id`) and look at its refunds.
2. **Refunded** (the amount matches the exception's `amount_minor`): record it with
   `gateway_execute_refund(<refund id>, <Flutterwave refund id>)` as the service role. That posts
   money-flows 5a or 5b and settles the row.
3. **Not refunded**: the database owner sends it again, which also closes the exception:
   ```sql
   select private.send_refund_again('<refund id>', 'Not on Flutterwave, checked <when>.');
   ```
   If there is any doubt, wait and look again: sending it is the step that cannot be undone.
4. After step 2, resolve the exception (`resolve_payment_exception`, the console's *Resolve*), writing
   down what you saw. If a refund you sent again times out again, the same row opens again (since
   `20261219220000`, with `previous_resolution` saying what you decided last time). Treat it as a new
   incident and start again at step 1.

**The send is written down before it goes out** (`private.refund_attempts`, through
`gateway_refund_begin`). An attempt that died before recording its answer, because the run hit
the function's time limit or the claim's lease lapsed, is found by the next claim and held the same
way, with the reason `previous_attempt_unanswered`, instead of being sent again. A refusal by our
own relay (`gateway_relay_*`, the section above), and one the worker tries again by itself, forgets
its attempt, because nothing was sent. `private.send_refund_again` forgets it too, which is why it
must only be used once somebody has looked.

The refund call's timeout is now 25 s (other calls keep 10 s), longer than the relay's 20 s upstream timeout. A slow
Flutterwave therefore comes back as the relay's `relay_upstream_timeout`, which the adapter
treats exactly like our own timeout, rather than as our call abandoned mid-flight. Transfers are
unaffected: they carry a `reference`, so a repeat answers `gateway_duplicate_reference`.

## Refunds that did not arrive: look every week (2026-12-22, D9)

Flutterwave can accept a refund before the money has arrived, mobile money above all: its own list
then shows it as pending (`pending-momo` [V]), and it says a refund takes 3 to 15 working days
[S-excerpt]. We record a refund as paid once it is accepted, because the money has left our balance,
and nothing asks about it after that. One that fails later sets off no alarm: this look is what finds
it. Finance does it once a week, and at once for a customer who says a refund never came.

1. The refunds we recorded as paid in the last five weeks, without those paid from the company's bank.
   The amounts are in minor units, so 275000 in NGN is ₦2,750; RWF has none.
   ```sql
   select r.settled_at::date as recorded, r.id, r.amount_minor, r.currency,
          r.gateway_reference as flutterwave_refund, p.gateway_charge_id as charge
   from public.refunds r join public.payments p on p.id = r.payment_id
   where r.status = 'succeeded' and p.gateway = 'flutterwave'
     and r.settled_at > now() - interval '5 weeks'
     and not exists (select 1 from ledger.transactions t
                     where t.kind = 'adjustment' and t.idempotency_key = 'refund-by-bank:' || r.id)
   order by r.settled_at;
   ```
2. In the Flutterwave dashboard, look each one up **by its own id** (`flutterwave_refund`). The charge can
   also show an older refund that failed and has been sent again since: that one is dealt with. No id in
   the list: ask Flutterwave, and do not go on to step 3.

   | It says | What to do |
   |---|---|
   | completed | Nothing |
   | pending, for up to 15 working days | Nothing yet. Look again next week |
   | pending for longer | Ask Flutterwave what holds it, with the refund's id. **Do not send it again:** the first one can still arrive |
   | failed | Step 3 |
   | nothing, or another amount | RB-03. Ask Flutterwave before anybody pays anything |

3. **It failed.** The customer is still owed the money. It should be back in our Flutterwave balance [A]:
   check that first, and ask Flutterwave if it is not, because sending it again takes it out once more.
   Then the database owner takes back that it was paid:
   ```sql
   do $$
   begin
     update public.refunds set status = 'pending', settled_at = null
     where id = '<refund id>' and status = 'succeeded'
       and gateway_reference = '<Flutterwave refund id>';   -- the one that failed
     if not found then raise exception 'this is not the refund we have as paid'; end if;
     perform public.gateway_fail_refund('<refund id>', 'failed_after_accepted');
   end $$;
   ```
   Only when Flutterwave itself says **failed**. Pending is not failed, and neither is a customer who
   has not seen the money yet: sending it again would pay them twice. If it answers that this is not the
   refund we have as paid, stop: somebody has already sent it again or paid it from the bank.
4. The refund is now a payment problem `refund_failed` like any other, and the health check fails until
   it is dealt with. *A refund the gateway refused*, above, has the rest: step 4 sends it again, step 5
   pays it from the company's bank. Tell the customer that it is late and is being sent again. The books
   took the money out when it was first sent, and neither step takes it out a second time.
