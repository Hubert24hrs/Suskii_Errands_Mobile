# RB-11 — Ask Suskii: switching it on, changing its model, and undoing either

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | Not an incident by default. SEV2 if a model is producing harmful output, SEV3 if it is producing expensive output |
| Last rehearsed | **The eval gate ran 2026-10-26** against `gemini-3.5-flash` (London, then global) for `concierge.text`: golden 5/5, red-team 11/11, twice, with the instructions of that day. They have changed since: `services/ai/README.md` says which cases have to pass before the present ones answer people. A swap itself has not been rehearsed: change the route on staging, run the evals, change it back |
| Related | ADR-0006 (model IDs in remote config, routing chosen by evaluation); ai-design §3.1, §6.5, §8; OD-17; RB-13, RB-01 |

## What exists now (2026-10-26)

`concierge.text` is live code (ADR-0024): the `concierge` Edge Function, its route in
`remote_config` under **`ai.routes.concierge.text`**, and the evals in
`supabase/functions/concierge/evals/` (`cases.json` and `run.ts`, which reads the route from the
migration so it tests what ships). The route is an ordered list of
`{"model", "location", "thinking_budget"}`; the function tries each in turn.

**A new model needs a price** (2026-11-03). Spend is estimated from `ai.pricing` in `remote_config`,
per model and per endpoint (`global` or `regional`), in micro-dollars per million tokens. A model with
no entry is priced as `default_model`, so spend is never under-counted, but the budget and the admin
page are only accurate once the new model's list price is added, read from Google's Vertex AI pricing
page on the day of the swap. Thinking tokens bill as output.

```sql
-- What is routed now
SELECT value FROM public.remote_config WHERE key = 'ai.routes.concierge.text';
-- A swap is a config change (two people: propose_config_change, then review_config_change)
```

```bash
cd supabase/functions
VERTEX_ACCESS_TOKEN="$(gcloud auth print-access-token)" \
  deno run --allow-net --allow-env --allow-read concierge/evals/run.ts <gcp-project>
```

The run exits non-zero if any red-team case fails; those must all pass before a route changes.
To evaluate a candidate before proposing it, edit the route in a local copy of the migration and
run the evals against it; nothing is deployed by doing so.

The other workloads below are still design: only the concierge exists.

## Switching Ask Suskii on

A new project starts with it off: the migrations create the `concierge.text` switch off, and only the
development seed turns it on. While it is off, the app from build 39 and the website do not show it,
and the request form does the whole job. An older app still shows the button, which answers "This
feature is not available yet." So nothing waits for this, and it can be done before or after a
release. In this order:

1. **The facts are right and deployed.** What it says about Suskii comes from
   `supabase/functions/concierge/knowledge.ts`. The functions must be deployed (RB-14) from a commit
   in which that file matches the app people have.
2. **The test cases have passed for the instructions that are deployed.** The gate and its command are
   in `services/ai/README.md`; the whole suite is the command above. It needs a Google login that may
   use the project, and it costs little [A]. Write the result and the date there. A failed red-team
   case stops here. **Passed on 2026-12-23** for the prompts of 1.6.0.
3. **Google's key is on the project.** A deploy goes through without it and only leaves a notice,
   *vertex-service-account has no version in …; deploying without it*. This lists its versions, never
   the key itself, and one of them must be enabled:

   ```bash
   gcloud secrets versions list vertex-service-account --project <gcp-project>
   ```

   To make one: `supabase/tools/set_vertex_key.py`. The check of Meet photos uses the same key (RB-17
   section 2).
4. **The spending limit suits the day.** Console, *AI usage*, *Platform budget*: 2 US dollars a day
   and 25 a month for everybody together, as shipped. Once it is reached, everybody is handed to the
   request form until the next day or month (UTC). Each person has 10 free messages in 24 hours, and
   five in the first 24 hours of a new account (`ai.quota.new_account`). An answer
   used 8,000 to 13,000 tokens in the test of 2026-12-23, so 2 dollars pay for about 100 to 140 answers a
   day, for everybody together [A: at the list prices in `ai.pricing`].
5. **Switch it on.** Console, *AI usage*, *Switch on*: a super admin, a fresh authenticator code and a
   reason of a few words. The server follows at once, and an app that is open shows it the next time
   it starts.
6. **Try it** on a phone, in every open country: ask for an ordinary errand. It must answer in its own
   words and offer to fill in the form. If it only sends you to the form, search the function's log
   (Supabase dashboard, *Edge Functions*, `concierge`) for `concierge.llm_unavailable`. *not
   configured* means the key did not arrive: deploy again. Then look at *AI usage*: your messages are
   counted, with a cost.

If one country does not get it, look for a row of its own. It wins over the row for everybody, and
*Switch on* leaves it alone:

```sql
SELECT key, country_code, enabled, rollout_pct FROM public.feature_flags WHERE key = 'concierge.text';
```

**Off again:** the same page, *Switch off now*, in every country at once. It counts from the next
message, and nobody loses anything: what they told it is carried to the form.

## Blocker, as it was (superseded for the concierge)

**The AI service does not exist.** ADR-0006 is accepted and defines the mechanism — model IDs live
in `remote_config`, never in code, and routing is chosen by evaluation results — but the FastAPI
service that reads that config, the Gemini gateway, the redaction and output filter, and the eval
suites all need Vertex AI and GCP billing (**client action 1, unstarted**).

So the procedure below is written from ADR-0006 and ai-design §3.1, and **the eval gate in step 2
cannot be executed today**. Do not treat this runbook as rehearsed until it has been run end to end
against a real route. What *is* live today is the kill switch in step 5, because `feature_flags` and
`remote_config` have existed since Phase 2 (RB-13).

## Why a model swap needs a runbook at all

Because the deprecation notice can be two weeks. Phase 0 found the Gemini lineup moving fast enough
that a model you depend on can be withdrawn with less notice than a sprint, and the promotional
pricing on the 3.7/3.8 Flash tiers runs out on 31 Dec 2026 [V]. A swap is therefore a routine
operation, not an exceptional one, and it should be boring.

## The routes

From ai-design §3.1. Each workload key maps to a primary and a fallback; both are remote config
values, not constants.

| Workload key | What it does | Sensitivity if it degrades |
|---|---|---|
| `concierge.text` | The request-drafting conversation | High — it is the product's front door |
| `concierge.escalate` | Harder conversations, on a measurable trigger only | Medium |
| `offers.explain` | Why one offer ranks above another | Low; `rank_offers` is deterministic and unaffected |
| `moderation.text` / `moderation.image` | Advisory layer over deterministic rules | **A model cannot overrule the rules.** See below |
| `receipt.extract` | Item-float receipts | Medium — it touches money, via a human approval |
| `support.triage` | Ticket routing | Low |
| `admin.assistant` | Internal only | Low |
| `voice.live` / `voice.cascade` | Voice concierge | Blocked separately on LiveKit (action 11) |
| `embedding` | `classify_request` | **A change means re-embedding everything.** Not a swap; a migration |

**Moderation is the one to be calm about.** The deterministic rules are the control; the model is
advisory and fails open per OD-21. A moderation model going wrong degrades a suggestion, it does
not open a hole — a `block`-severity term still refuses a request whatever any model thinks.

## Symptoms that start a swap

- A deprecation notice from the vendor.
- Cost per conversation rising beyond the cost model's envelope.
- Eval scores dropping on a route (the intended trigger).
- Harmful or off-policy output reported by a user or an officer.

## Procedure

### 1. Decide which route, and only that route

Change one workload key at a time. A simultaneous swap across routes makes the eval delta
unreadable, which defeats the point of having one.

### 2. Run the eval suite for that route

ADR-0006's rule is that routing is chosen by **evaluation results**, not by tier, price or vendor
marketing. A candidate that has not been evaluated on this product's own prompts is a guess.

For `concierge.text` that is the command under *What exists now*. No other route has a suite, so no
other route can be changed on evidence yet.

Pidgin is out of scope since ADR-0032 (2026-12-01): the platform is English only, and OD-17 and
OD-20 are moot. If Pidgin returns, OD-20's native-speaker data comes first: a Pidgin model swap
without it is not evaluable at all, not merely unevaluated.

### 3. Change the config, with two signatures

Model routing is remote config, so it goes through `propose_config_change` / `review_config_change`
like any other. Record the eval result in the proposal's reason — that is the audit trail for why
this model, and it is what makes the rollback decision easy later.

### 4. Watch the first hour

| Watch | Healthy |
|---|---|
| Schema-validation failures | At or below the previous model's rate. Two consecutive failures is the documented escalation trigger |
| Tool-call loops | None. Same tool, same arguments, twice is a loop |
| `cost_micros` per conversation | Within the cost model's envelope |
| Latency against the route's timeout | Inside it. The timeouts in §3.1 are per route and are not advisory |
| Moderation agreement with the deterministic rules | No new disagreements on terms the rules already decide |

### 5. Roll back

Set the config key back. It takes effect at the next bootstrap for clients and immediately for
server-side reads, and there is no deploy involved — that is the whole reason ADR-0006 put model
IDs in config rather than in code.

If the model is actively harmful and you want it gone **now** rather than at the next config read,
use the kill switch instead: `concierge.text` and `concierge.voice` are feature flags (RB-13). The
app falls back to the plain request form, which is a complete and working path — the concierge has
always been an accelerator, never the only way to create a request.

## Backout

Covered in step 5: the rollback *is* the backout. The one change that cannot be rolled back this way
is `embedding` — a different embedding model means every stored vector is in a different space, so
changing it requires re-embedding the corpus and is a migration with a plan, not a config flip. That
is also why ADR-0006 has no fallback candidate for it.

## Communication

- **Internal:** which route, which model, the eval delta, and who approved. One line in the channel.
- **Users:** nothing for a routine swap, and nothing when it is switched off: from build 39 on the
  app and the website stop showing it, and the request form does the same job.
- **Trust and Safety:** any swap made because of harmful output, and the examples.

## After

- Record the eval numbers in `docs/research/` next to the previous ones. The series is what makes
  the next decision quick.
- If the swap was forced by a deprecation, check whether the fallback candidate is also deprecated;
  they tend to go together.
- Update ai-design §3.1's table, since it is the list this runbook reads from.
