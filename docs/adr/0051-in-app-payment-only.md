# ADR-0051: Errands are paid only in the app; direct (cash) payment is removed

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-15 |
| Deciders | Owner, for the client (decision of 2026-12-15: "in-app payment only, never cash"); Claude Code for the design |
| Supersedes | ADR-0025 (direct payment) in full. **Amends** ADR-0034: its header's "direct payment stays available as a country setting" no longer holds, and decision 8's switch per country is now the only mode. **Amends** ADR-0029: Rwanda no longer runs on "direct payment" terms; every other term stands. ADR-0041's waiver of `payment_methods` for a direct-payment country no longer has a case to apply to |
| Related | ADR-0002 ("held", never "escrow"), ADR-0034 (Flutterwave), ADR-0039 (fixed egress IP), ADR-0040 §4 (expand, then contract), ADR-0041 (payment methods per country), OD-04 (goods money), OD-12, OD-29, OD-30 … OD-35, OD-72; money-flows 3a–3d; RB-08, RB-13, RB-15 |

## Context

ADR-0025 (2026-11-21) was the launch stop-gap: Google had granted production access, but the
personal Play account could not carry financial features and no gateway existed, so a country could
run with `config.client.payment_mode = 'direct'`. The customer tapped **Confirm hire**
(`confirm_hire`, transition 32), paid the provider in cash or by transfer, and the app moved no money.
Shopping ran on a goods cap that the provider recorded against a receipt (`record_goods_receipt`).

The reasons for that stop-gap have since gone. The app moved to the Faberon organisation Play
account on 2026-12-04 [V: Play notification, CLAUDE.md]. In-app payments through Flutterwave were
built and proven on staging in test mode (ADR-0034; RB-02): checkout, held funds, 10% commission,
earnings, withdrawals. Payouts through the fixed-IP relay (ADR-0039) succeeded on staging on
2026-12-14 and 2026-12-15 (RB-04) [S: observed on staging].

On 2026-12-15 the owner decided that errands are paid **only in the app**. The customer pays Suskii
through the Flutterwave checkout, the money is held until the errand is done, and the provider is
paid out after it. No country may run in direct mode any more.

Removing direct mode removes the screens that let a shopping errand settle its goods at the door.
The in-app alternative, the item float (OD-04, `…20260921121300_item_float`,
`…20261012120000_float_top_ups`), existed on the server but no client called it. Worse, a provider
on a float job could never be paid: `recognise_earnings` raises `ERR_ITEM_FLOAT_PENDING` while a
receipt is unapproved, and the auto-approval sweep only fires once a receipt exists. So the
float flow had to be made to work end to end in the same change.

## Decision

**D1 — Expand, then contract (ADR-0040 §4).** `public.jobs.direct_payment`, `goods_spent_minor`,
`goods_receipt_path` and `goods_recorded_at` **stay in this release**. App builds already installed
select `direct_payment` and `goods_spent_minor`, and dropping the columns would break their request
lists. Nothing writes them any more, and no client in this change selects them. A later migration
drops them once `min_supported_app_version` has passed every build that selects them. The index
`jobs_direct_confirmed` is dropped now.

**D2 — One migration, `20261215130000_remove_direct_payment`.**
1. **Drain guard first.** It takes `LOCK TABLE public.requests IN EXCLUSIVE MODE`, so no hire can
   slip in while it runs. If any job with `direct_payment = true` belongs to a request that is not
   `closed` or `cancelled`, it raises with the count per status, the ten oldest request ids and a
   HINT that explains how to drain them. A live cash job is never stranded. Requests not yet
   hired in a formerly direct country that carry a goods cap are reported with a NOTICE, not
   refused, because nothing is charged until the customer pays.
2. **Countries.** `config.client.payment_mode` is stripped where it is `'direct'`. Absent means in
   the app to every client build ever shipped. Every such country gains
   `config.server.payment_providers` and `payout_providers` `["flutterwave"]` **only where it names
   none**, matching the wave-1 packs (`20261210130000`). An approved value is never overwritten.
   The CHECK `countries_payment_mode` now allows only an absent key or `'in_app'`.
3. **Replaced before anything is dropped**, from their latest bodies with only the direct branches
   cut: `private.country_pack_gaps` (every country now needs providers and payment methods),
   `public.cancel_job`, `public.get_payment_quote`, `private.pay_out_settled_jobs`, and
   `public.concierge_begin_turn` (it no longer returns `payment_mode`). Signatures and grants are
   unchanged.
4. **Dropped**, triggers before their functions: `payments_refuse_direct`,
   `disputes_refuse_direct`, `requests_require_goods_receipt` and their functions. The cron job
   `direct-jobs-close` is unscheduled only if pg_cron is installed and the job exists. Then
   `private.close_direct_jobs(integer)`, `public.confirm_hire(text, uuid)`,
   `public.record_goods_receipt(text, uuid, bigint, text)`, and last
   `private.country_payment_mode(char)`.
5. `private.do_assign_job` and `private.assign_job` are unchanged. The paid path is now their only
   caller.
6. **No new error codes.** `ERR_DIRECT_PAYMENT_ONLY`, `ERR_PAYMENT_REQUIRED` and
   `ERR_GOODS_OVER_CAP` become `retired` in `contracts/v1/error-codes/codes.json`, and
   `check_preview.py` fails if anything newer raises one again. Job transitions 32 and 33 stay in
   `state-machines/job.json` with a `retired` field, because older migrations still contain their
   literal pairs.

**D3 — Seed.** `supabase/seed/01_reference.sql` gives Rwanda (and Nigeria) `in_app` with Flutterwave
payment and payout providers, like the other packs.

**D4 — The goods money works end to end in the app** (OD-04, money-flows 3a–3d). In the same
migration:
- **The provider can upload the receipt.** The `receipts` insert policy asked `payments` as the
  uploader, and since `20261208120100` a provider reads no payment row, so every upload was refused.
  `private.may_upload_float_receipt(uuid)` (definer rights, empty `search_path`) answers instead. It
  says yes only to the job's provider or worker, and only while a held job payment carries a float
  that has not been released.
- **Completion waits for the receipt.** A new trigger, `requests_require_float_receipt`, refuses
  the move to `completed_by_provider` with `ERR_PROOF_REQUIRED` (detail `float_receipt`) until a
  receipt, or an open or paid top-up, exists.
- **A job confirmed without a receipt can recover.** `submit_float_receipt` and
  `request_float_top_up` accept a **first** receipt or a **first** top-up while the request is
  `confirmed`, never a second.
- **A receipt of nothing needs no photo** (`p_storage_path` NULL when `p_spent_minor` is 0).
- **No cancelling after the goods are bought.** `cancel_job` refuses once a receipt above zero or
  any top-up exists, because the provider has paid for the goods. The way out is a dispute.
- **Disputes settle the goods.** `resolve_dispute` settles the goods money on the receipt first,
  then decides the price. Unanswered top-ups settle as the expiry sweep settles them, and no receipt
  counts as nothing bought.

The clients follow the latest SQL:
- **Provider.** A goods card on the job screen files what was spent, with a photo, or asks for a
  top-up when the goods cost more than the float. **Mark complete** waits for it.
- **Customer.** The request page shows the receipt and its photo, lets the customer approve it,
  says when it approves itself, and lets them approve or decline a top-up. An approved top-up is
  paid on the existing payment page as its own payment kind.
- **OD-04 holds**: a receipt above the float is never charged automatically.

**D5 — Terms of service and marketing copy are not changed here.** The live site must describe the
live app until the cut-over. A rewritten draft goes to counsel separately.

## Consequences

**Good:** one way to pay, so customers' money is held (ADR-0002) and both sides are protected by
disputes and refunds, which direct payment never offered. Commission and the service charge apply
everywhere (ADR-0034, ADR-0040). A provider on a shopping errand is reimbursed from the prepaid float
rather than carrying up to the cap at their own risk. The code loses a second mode that every money
path had to branch on.

**Bad / costs, and what the next production release must carry:**
- **The next production release must ship with in-app payments live on its backend.** That means
  Flutterwave live mode (never without the owner's explicit go-ahead), the production relay and its
  whitelisted IP (ADR-0039), counsel's sign-off on holding customers' money (OD-12), and the Play
  financial-features declaration changed from "none" (OD-29, `docs/store/play-data-safety.md`).
  `docs/HANDOVER.md` §8 is the ordered list.
- **The live testers' backend still runs Nigeria and Rwanda in direct mode until launch day**,
  with real direct jobs. Production will be a new project built from the migrations (owner,
  2026-12-15), so it starts in the app with nothing to drain. The testers' backend is drained first
  and then retired, or migrated by hand; the migration refuses while any direct job is open. The
  procedure is RB-08, *Cut-over from direct to in-app*, and has not been rehearsed. Draining takes
  at least 48 hours by the default windows, and nobody can hire on that backend meanwhile.
- **Merging to `main` deploys the migration and the functions to staging** (`pipeline-main`), so
  staging must hold no open direct job when it merges.
- **Release order runs both ways, so it is one coordinated cut-over.**
  - App builds released before the in-app checkout (#164, 2026-12-09) cannot pay in the app. Build
    35, the one live on Play, is one of them.
  - No build released before this change can file a float receipt. After the migration, its
    completion gate stops those builds from finishing a goods errand.
  - The new builds in turn need the migration: without `may_upload_float_receipt`, every receipt
    upload is refused.
  - So the cut-over needs a new build and an update prompt. **Neither app enforces
    `min_supported_app_version` today** (RB-13: no screen reads it), so the prompt has to be built
    and shipped before it can be relied on.
- **The kept columns are a debt.** A later migration drops them once `min_supported_app_version` has
  passed the builds that select them.
- **Goods caps become floats.** A request from the direct era that carries a goods cap and is still
  `agreed` at the switch is charged the cap as an item float when it is paid in the app. The quote
  shows it before paying. The float surcharge is 0 while the platform bears the gateway's fees
  (`private.float_fee_surcharge_bps`, ADR-0040 §6), so the customer pays the price, the 5% service
  charge and the float. The migration lists such requests in a NOTICE.
- **New owner questions, OD-72:**
  - The goods reimbursement stays in the provider's wallet until they withdraw it, because
    `pay_out_settled_jobs` pays only the job's net share.
  - A dispute officer cannot correct a bogus receipt amount.
  - A float job confirmed before the migration whose provider never files a receipt stays
    unsettled.
- **Backend follow-up.** `private.auto_approve_float_receipts` counts from `jobs.completed_at`, so a
  receipt filed or corrected late is approved at the next hourly sweep. It should count from when
  the receipt was submitted.

**Follow-on work:**
- Contracts MAJOR: `confirm_hire` and `record_goods_receipt` removed (`contracts/CHANGELOG.md`, the
  HANDOFF note "2026-12-15 — direct payment removed").
- The concierge's v2.1 and v3.1 prompts go through the eval gate in `services/ai/README.md` before
  deployment.
- The golden screenshots of the changed screens are re-recorded on Linux CI.
- The published terms are rewritten for in-app payment and reviewed by counsel before the cut-over
  (OD-34).
- The contract migration for the four columns.

## Alternatives considered

| Option | Why not |
|---|---|
| Keep direct mode as a country setting (ADR-0034's position) | The owner ruled it out: no country may run direct. A dormant second mode also keeps every money path branching |
| Drop the four `jobs` columns now | Installed builds select two of them, and their request lists would fail. ADR-0040 §4 is the precedent |
| Remove direct mode without making the goods money work | Shopping errands would have no way to settle, and providers on float jobs would never be paid |
| Charge a receipt above the float automatically | OD-04 forbids it: the customer approves a top-up |
| Migrate open direct jobs into the paid path | They were hired with nothing held. There is no payment to settle, so draining them through their own path is the only honest finish |

## Revisit when

`min_supported_app_version` has passed every build that selects the kept columns (then write the
contract migration); the owner answers OD-72; counsel answers OD-12.
