# RB-05 — The identity vendor is down, and how an ID is checked by hand

| | |
|---|---|
| Owner | Claude Code / ops / Verification |
| Severity | SEV2. Not SEV1: nobody is in danger and no money is at risk. It is a growth stop, not an outage |
| Last rehearsed | **2026-10-26, on staging**, the half that exists (rehearsal record below): two of the three things this runbook told on-call to do could not be done. The queue-depth query fails as the database owner, and the verification switch did not exist. Both fixed; **the switch still does nothing on a phone or on the website**, because neither reads this one (RB-13). The vendor half cannot be rehearsed until a contract exists |
| Related | OD-13 (selfie-check frequency), ADR-0007, ADR-0062, ADR-0063, [ADR-0070](../adr/0070-the-id-in-one-form.md) (the ID in one form); PRD SH-06, SH-07, PR-02…PR-08; RB-01, RB-02, RB-13 |

## Read this first

**There is no identity vendor.** Smile ID is chosen on paper (OD-13) and not contracted — client
action 7, unstarted. What exists today is everything around the vendor: the `kyc` schema no client
role can reach, verification sessions and steps, the officer queue with a no-self-review rule,
blind-indexed identity documents, `audit.kyc_access` written *before* any URL is produced, and
document expiry that lapses the standing with it.

So this runbook covers the part that exists — the queue, the rules and the recovery — and marks the
vendor-specific steps `[VENDOR]`. Those cannot be rehearsed until there is a sandbox. **What staff do
with an ID every day is in [*Checking an ID by hand*](#checking-an-id-by-hand).**

**Until a vendor exists, there is no face step at all** (ADR-0062, 2026-12-20). A provider's steps
are the ID kind and number they type and a photo of the ID, and an officer holds the number
against the photo through `get_kyc_step_payload`. There is no police clearance either (the owner,
2026-12-21, ADR-0063). A country can ask for one again through `kyc_steps_provider`, but only once
the app and the website record the `criminal_record_check` consent, which they do not yet: until
then nobody applying through them in that country can be verified. The ID number and the police
clearance are sent only through their own functions (`submit_kyc_step` refuses both, and the face
checks), so an ID number in the queue has its number on file. One sent the old way, before
2026-12-21, may not: `decide_kyc_step` refuses to approve it, and the officer rejects it so the
person sends the number again.

**A number without its photo waits for the person, not for staff** (`20261230120000`). People send
the number and leave before the photo. They read that the step is not done, the Dashboard and the
alarm do not count it, and it cannot be approved (`ERR_KYC_INCOMPLETE`). The officer's page goes on
listing it, because a number keeps everybody else from using it and only a refusal lets it go. So
leave it alone, unless somebody else shows that the number is theirs: then refuse it.

**An approval can be taken back**: staff console, Verification, tab *Decided*, *Take back this approval*.
The dialog says what follows for the person and for errands they have agreed to. That rests on the
payment repair (`20261230130000`): without it a payment for somebody who may not work any more would
get stuck. `reopen_kyc_step`, which the button calls, comes later in the order of the migrations, so a
server that knows it has the repair as well. [How it is done](#taking-an-approval-back).

The face step returns only by
configuration: once a vendor is contracted and its integration is live, add `provider_facial` back
to `remote_config` `kyc_steps_provider` through a config change. Never add it before then: a step
nothing can complete stops every provider in the country from being verified, which is what audit
R.15 found on the new production project.

## Checking an ID by hand

This is what verification is today: a person compares what somebody typed with the photo of their ID
(ADR-0070). It takes a verification officer or a country admin for the person's country, or a super
admin, and an authenticator code from the last five minutes. Nobody decides about their own ID, nor about
an account they opened for somebody.

1. **Console, *Verification*, tab *ID documents*.** One line for each person, the longest wait on top. A
   line that says *No photo yet* or *Photo refused* waits for the person and not for you. It stands below
   the others, and the number in the tab leaves it out.
2. ***Open*.** What the person typed and the photo stand side by side for 60 seconds. Every opening is
   written into the access log, so open an ID to decide about it and for nothing else. *Not given* means
   that nobody was asked for it.
3. **Compare** the kind, the number character by character, the country that issued it, and the name and
   the birth date where they are given. Read the end date on the photo too: an ID that has run out is
   refused. *The person did not name a country* stands beside a passport or a licence that an older
   version of the app has sent. It does not ask, so you see the country of the account. That is no reason
   to refuse, also when the photo shows another country: the rest decides.
4. **Decide the number and the photo, each by itself**, in any order. *Approve* stays off until the photo
   was on your screen, and a number cannot be approved without a photo that waits or is approved. Once
   both are approved, and nothing else is asked for in that country, the person can work at once.
5. **A refusal needs a reason.** The person reads it, and it decides what they are asked for next. The
   dialog says so before you confirm:

   | Reason | When you refuse the number | When you refuse the photo |
   |---|---|---|
   | Document unreadable | The number and a new photo. The photo goes with it in the same press | A new photo. The number stays |
   | Document expired | The number and a new photo. The photo goes with it in the same press | The number and a new photo. The number goes with it in the same press |
   | Details do not match | The number. The photo stays | A new photo. The number stays |
   | Other | The number. The photo stays | A new photo. The number stays |

   Where the person is asked for both, both are refused: the number first, then the photo, for the same
   reason. A half that is approved already loses its approval. An app before version 1.7 asks for what is
   refused and for nothing else, so with the old photo left standing its user would send a new number, and
   you would have that beside the photo of the old ID. Should only the first of the two go through, the
   page says so: do the same with the photo.

   One half stays only while it waits or is approved itself. *Other* tells the person to ask support for
   details, so tell support why. The page has a word for each half: *In review*, *Approved* or *Rejected*.
   The person reads one for the whole ID: Pending, Verified or Rejected, and before that what is missing.
6. *This person has sent something new since you opened it* means just that. Open the ID again. *This item
   has already moved on* means that somebody has decided about it since: open it again as well, and look at
   how the other half stands.

The kinds of ID are the country's own list (RB-08): in Nigeria the NIN, the passport and the driver's
licence, in Rwanda the national ID, the passport, the driver's licence and the cards for foreign residents and
refugees. A BVN or a voter's card that is on file from before is still decided like any other, and an approval
of one stands. Somebody who reads that they have sent their ID several times today can send it again after
midnight UTC.

**What the person hears** is an alert on their phone, or, when none reached a phone, one short email with
no name, number or reason in it (ADR-0079). No such email goes out before the project has the key for it:
the owner runs `python supabase/tools/set_resend_key.py`. `mail.id_decisions` switches the emails off.

### "This number is also on file for another account, under another country"

Two countries can give out the same number, so the warning alone proves nothing. Look at the country on the
photo first.

- **A country was named.** Approve only when the number and the country are the ones on the photo. When
  the photo shows another country, refuse the number with *Details do not match*.
- **None was named.** The country on the photo counts. When it is not the one of this account, tell a super
  admin before you decide, because the other account may show the same ID.

When you believe that both accounts show one and the same ID, approve neither and tell a super admin: the
page does not say whose the other account is.

### Taking an approval back

1. Tab *Decided* lists what was approved and refused in the last 90 days. *Take back this approval* opens
   the ID and asks for the reason; for any other paper it asks right in the list. An ID that is open has the
   button under each half that is approved. What the person is asked for next is in the table above, and
   the other half goes too where it says so.
2. Read *What follows* before you confirm. The person is not verified any more and gets no new work until
   a new one is approved. An errand that is paid can be finished. One that was agreed and is not paid can no
   longer be paid for, and a customer who pays on a page that was open gets everything back (RB-02,
   `provider_unavailable`).
3. *This was decided again in the meantime, so nothing was taken back* means that the approval you saw is
   not the one that stands now. The list is read again: look at it once more.

**While a provider is suspended** only a super admin takes back the approval of their ID number (from
`20261231210100` on), because a number that is taken back is free for every account at once. *This provider
is suspended until* stands in the list and in the open ID, and there is no button for the number. Nobody
takes on work during a suspension, so nothing is lost by waiting until it is over.

- The photo can be refused, and its approval taken back, at any time. Only *Document expired* has to wait
  while the number is approved, because that takes the number along.
- A number that still waits is decided as always.
- A super admin has the button, and the page asks them first. It is for a number that belongs to somebody
  else. The suspension goes on as it was.

**An approval older than 90 days** is not in the list any more. Those of a provider who is suspended are still
there, and for 90 days after the suspension has ended: at the end of the list, by their own date. As long as
something else of an ID waits, the person is in *ID documents*, and the button is there. With nothing waiting
the page has no way to it yet, so tell whoever looks after the code. Production opened on 24 December 2026, so
this cannot come up there before late March 2027. Whoever has to stop working at once can be suspended at any
time (*Directory*).

### Their ID has run out, and the new one has another number

A passport or a licence often gets a new number, and nobody can change an approved number by themselves. When an
officer refuses either half with *Document expired*, the other one goes with it, and the person is simply asked
for the whole new ID. What follows is for everybody else, such as a provider who is approved and writes before
anybody has asked. The form, too, sends people to *Help & support* where it can take a photo and no new number.

1. Support asks whether they have the new ID in their hands, and asks for no number and no picture: those
   belong in the form.
2. Look whether they have an errand that is agreed and not paid. From the next step on it cannot be paid
   for, and they get no new work until the new ID is approved.
3. A verification officer takes back the approval of the **photo**, with the reason *Document expired*. The
   approval of the number goes with it in the same press, so that one step is enough. Every version of the
   app and the website then ask the person for the whole ID. Look at the ID once more: both halves have to
   say *Rejected*. While the provider is suspended this waits, as said above.
4. The new ID comes in as any other does. Look for it the same day, because until then this person earns
   nothing.

An ID that keeps its number, as a NIN does, needs none of this: the person sends the new photo when the
page asks for one.

### The name and the birth date

The form asks for the first name, the surname and the birth date only while the switch `kyc.id_details` is on
(RB-13). Until then every ID says *Not given* there, and so will an ID that an installed app sends after that
day. That is no reason to refuse one: the number and the photo decide.

## The rule that does not bend

**No automatic approval, ever, for any reason, including this one.**

An outage makes the queue long. A long queue is an argument for more officers or a slower funnel.
It is never an argument for approving unverified people, because the verification is what stands
between the platform and somebody using a stranger's identity to be alone with a customer. If you
find yourself reasoning towards "just this once, to clear the backlog", stop and escalate to the
Head of Trust and Safety instead.

`public.decide_kyc_step` requires a human officer, refuses self-review, and writes an audit row. It
has no bypass and must not be given one.

## Symptoms

- `[VENDOR]` The vendor's status page, or timeouts from the liveness SDK.
- Users stuck on the verification screen; support tickets saying "it keeps failing".
- `kyc_review_queue` growing faster than it is drained; `kpi_verification_queue` climbing.
- Sign-ups completing but nobody reaching `verified`.

## Impact

- **Customers** are not affected: they are not asked for an ID (ADR-0021), unless the setting
  `customer_verification_required` is on for their country. It is off everywhere by default.
- **Providers** cannot complete onboarding, so supply stops growing.
- Nobody already verified is affected. Existing jobs, payments and chats are untouched.

That asymmetry is the whole shape of this incident: it hurts tomorrow's business, not today's users.

## Immediate actions (first 5 minutes)

1. Open the incident (RB-01). Say clearly that no one already verified is affected — it stops the
   channel from escalating past what this is.
2. Confirm the blast radius:
   ```sql
   SELECT status, count(*) FROM kyc.verification_sessions
   WHERE created_at > now() - interval '6 hours' GROUP BY 1;
   -- What is waiting, per country. Not kyc_review_queue(): that needs a signed-in officer and
   -- refuses the SQL editor (ERR_UNAUTHENTICATED), which is where on-call is.
   SELECT p.country_code, count(*) AS waiting, min(s.submitted_at) AS oldest
   FROM kyc.kyc_steps s JOIN public.profiles p ON p.user_id = s.user_id
   WHERE s.status = 'in_review' GROUP BY 1;
   ```
3. `[VENDOR]` Confirm it is the vendor and not us: their status page, then a single manual sandbox
   call. A DNS or credential problem on our side looks identical from the app.
4. Turn off the screen that cannot work, rather than letting people fail repeatedly at it. Flip
   `kyc.verification_entry` off (RB-13's upsert, globally or for the affected country) and let the
   app show "verification is temporarily unavailable" instead of a liveness SDK that times out. A
   user who fails three times assumes they are the problem. **No app build and no website reads this
   flag yet**, 1.6.0 included (RB-13): flipping it changes the server and nothing on a device, so until
   one does, step 4 is a support message, not a switch.

**Stop conditions.**

- **Never auto-approve.** See above.
- **Never approve from a document alone** because liveness is down. The document proves the identity
  exists; liveness proves the person presenting it is alive and present. They are different claims.
- **Never lower the bar per country** to keep a launch date. That is OD-13, and it is the client's
  decision to take in daylight, not on-call's to take at 3 a.m.
- **Never read a document** outside a review. `audit.kyc_access` records the read *before* the URL
  exists, and there are two legitimate reasons: an ID that waits (`kyc_review`), and an approval that may
  have to be taken back (`kyc_recheck`).

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Sessions starting | `kyc.verification_sessions` created in the last hour | Roughly the sign-up rate |
| Where they stop | session steps by kind and status | No single step holding everything |
| `[VENDOR]` Vendor reachable | Status page, one manual sandbox call | 200 with a verdict |
| Queue depth and age | `kyc_review_queue()`, oldest `created_at` | Within the review SLA |
| Officers available | `admin_users` with `verification_officer`, and their `aal2` | Enough, and all MFA-enrolled |
| Expiry sweep | `kyc-expiry` cron, 02:41 daily | Ran; lapsed standings match expired documents |

## Resolution

**A. Vendor outage.** `[VENDOR]`

1. Queue rather than fail. Sessions already started stay open; they do not need restarting.
2. Tell waiting users a time, not a platitude.
3. When the vendor recovers, drain oldest-first and watch the first few verdicts by hand — a vendor
   coming back up sometimes returns nonsense for a few minutes.

**B. Our side: credentials or configuration.**

Rotate or repair per RB-10. Nothing in the KYC path is safe to "temporarily hardcode".

**C. The queue is long but the vendor is fine.**

This is a staffing incident. More officers, or a slower funnel. Publish the honest wait time; an
applicant who knows it is three days is calmer than one who is told "soon" for three days.

**D. Documents expired en masse.**

The expiry sweep lapses a standing when the document behind it expires — by design, because a
provider working on an expired licence is the client's legal exposure. If a large cohort lapsed at
once, it is because they were onboarded at once. Do not un-lapse them; re-verify them, and stagger
the next intake.

## Backout

Re-enable the verification entry flag once the vendor is confirmed healthy. If a cohort was
re-verified in a hurry, sample ten of them properly afterwards.

## Communication

- **Users mid-verification:** in-app, with a time. This is the group that will otherwise churn.
- **Providers blocked from onboarding:** they may be turning down other work to join. Say when.
- **Head of Trust and Safety:** on every KYC incident, without exception.
- **Regulator:** not for an outage. Only if documents were exposed (RB-07).

## After the incident

- Timeline within 24 h, including the maximum time anybody waited.
- If a manual approval happened, it is a serious finding and goes to Trust and Safety, whatever the
  reason.
- If the queue was the constraint, file the staffing follow-up rather than quietly relying on the
  next person to absorb it.
- `[VENDOR]` Add the vendor's observed failure mode to the diagnosis table.

## Rehearsal record

| Date | Environment | What ran | Result |
|---|---|---|---|
| 2026-10-26 | **Staging** (`suskii-staging`) | Step 2's two queries as printed, from the SQL editor's position (the database owner, no signed-in user); `kyc-expiry` in `cron.job`; step 4's switch in `feature_flags` and RB-13's table; the apps' handling of `feature_flags` | The sessions query ran (no sessions on staging). **`SELECT count(*) FROM public.kyc_review_queue()` failed with `ERR_UNAUTHENTICATED`**, because the queue is an officer's view and needs a signed-in officer: replaced with a direct count by country that runs as the owner and names nobody. `kyc-expiry` scheduled `41 2 * * *`, last run succeeded. **Step 4's flag did not exist** anywhere: `kyc.verification_entry` is created by `…20261026170000_kyc_entry_switch`, on. **No screen in the mobile or web apps reads any feature flag**, so this switch and RB-13's are inert on devices (HANDOFF part 19, X.1). The decision rules (officer only, no self-review, audit row) are not re-run here: `22_kyc_test` asserts them on every build |
