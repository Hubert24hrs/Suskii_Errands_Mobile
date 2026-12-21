# Play Console: Suskii Meet declarations

| | |
|---|---|
| Owner | Claude Code (answers); the owner enters them in Play Console |
| Date | 2026-12-01 |
| For | App 1.5.0 (Suskii Meet v5, M1), public in Nigeria and Rwanda (owner decision 2, 2026-12-01) |
| Related | Meet v5 design §8.1, §8.10, §8.11; [play-data-safety.md](play-data-safety.md); [meet-copy-rules.md](meet-copy-rules.md); RB-15 §3.4; RB-17; OD-37, OD-38, OD-42 |
| Status | **Draft answers.** The account holder is responsible for what Play Console says (RB-15, client action 26). Counsel has not reviewed the legal points (OD-42) |

Every answer below is written from what the code does on `main` after this pull request **and**
the auto-approve pull request (`feat/meet-public-auto-approve`, ADR-0031), with photos approved
automatically (owner decision 1, 2026-12-01, superseding OD-41). Until ADR-0031's migration is
applied, every photo still waits at `pending_review` for a person, so neither these answers nor the
pages are true yet: follow the Owner steps in order. Where Play
Console's exact wording was not read on the day, the answer is marked `VERIFY-IN-RESEARCH`: read
the question in the console and answer it by the rule given, not by matching the words.

Enter the declarations **before** the 1.5.0 build is sent for review, in one submission with it,
so the review sees the feature and the declarations together.

## 1. Child Safety Standards (App content)

Google Play's Child Safety Standards policy applies to apps in the Social and Dating categories
and to anonymous and random chat apps [V: Play Developer Policy Center, "Child Safety Standards
policy", support.google.com/googleplay/android-developer/answer/9878809, read 2026-12-01]. Meet is
a dating and social feature, so the declaration is completed whatever category the listing uses.
If App content does not show a Child Safety Standards section while the app is in *Lifestyle*,
complete it anyway once it appears, and do not change the category to make it appear: the app's
main purpose is still errands.

| Play Console item | Answer |
|---|---|
| Published standards: URL | `https://suskiierrand.com/en/legal/child-safety` |
| What the page must do [V: help article answer/14747720] | Load without errors, be publicly reachable, mention CSAE or child safety, and name the app or developer as on Play. The page names **"Suskii : Errands & Meet"** in its first line (renamed with the Play listing on 2026-12-08, ADR-0044, and deployed once Play has approved the name), prohibits CSAE explicitly, and is in the site footer and sitemap |
| In-app mechanism for user feedback | **Yes.** Suskii Meet → Safety centre → *Report a child-safety concern* (no subject needed, `meet_report` with subject `none` and reason `child_safety`), plus *Report* on every Meet profile, photo, status, message and game answer with the reasons *Under 18* and *Child safety*. Reporting never leaves the app |
| Addresses CSAM (self-certification) | **Yes.** On actual knowledge: an automatic discovery hold on the reported profile (`child_safety_report` / `underage_report`, OD-49), removal of the content, evidence preserved in restricted storage, a suspension with the phones barred (`admin_meet_suspend`, `meet_banned_devices`), per RB-17. A permanent ban needs a second admin to approve it (`admin_meet_approve_ban`), so the published page says "suspend" until two admins exist. **This Yes assumes Owner step 3 is done**: with no admin account nobody can remove content or suspend anyone, and nothing alerts anyone when a report arrives |
| Complies with child safety laws (self-certification) | **Yes** (again assuming Owner step 3), including a process to report confirmed CSAM to NCMEC (the policy's own example) or the relevant regional authority. Today that process is RB-17: preserve, ban, and escalate to the owner the same day, who reports to NCMEC's CyberTipline (`report.cybertip.org`) and to the authority counsel names for Nigeria and for Rwanda (OD-42, `VERIFY-IN-RESEARCH`) |
| Child safety point of contact: name | **The owner's own name** (Play asks for a named individual who can speak to the app's CSAM prevention practices [V]). Not written here because this file is public |
| Child safety point of contact: email | `childsafety@suskiierrand.com`. It must exist before it is entered: see Owner steps |

## 2. Target audience and content

| Item | Answer |
|---|---|
| Target age groups | **18 and over only** (unchanged since 2026-10-25, OD-28) |
| Restrict Minor Access | **Tick it.** Google then keeps users it identifies as minors from finding, installing or buying the app (design §8.1 L1). This is new: the 2026-10-25 answers did not include it |
| Appeals to children | No |

## 3. Content rating (IARC questionnaire, retake)

**Where the "Cash rewards" descriptor comes from.** RB-15 §3.4 records the 2026-10-25 answers:
category *All other app types*, and **"cash rewards = yes, because referrers are paid cash"**. That
one answer produced the *Cash rewards* descriptor, most of the 18+ ratings and, in Germany,
*Gambling with cash payouts*. It was true for the in-app payment design. It is not true now:
under direct payment (ADR-0025, 2026-11-21) "there is no settlement, payout, commission or referral
reward", and the published terms say "While customers pay providers directly, referrals earn no
cash". Customers paying a provider for an errand is payment for a service, not a reward or prize.
Meet in M1 has no purchases, and its games have no stakes and no prizes (design §8.9).

So the retake answers **No** to the cash rewards question.

**2026-12-15: superseded for the next errands release** (ADR-0051). Direct payment is removed, and
the in-app build brings back held payments, payouts and referral rewards. Before that build ships,
the *Financial features* declaration must change from "none" (`docs/store/play-data-safety.md`,
RB-15 §3.4). The IARC questionnaire must be retaken with the cash-rewards question answered
**Yes if referral commissions pay out in cash**, as on 2026-10-25. The table below is the
direct-era retake, kept as the record. Its Meet answers still stand. Play shows the questionnaire again when
Meet's answers change, so make both changes in the same retake.

**2026-12-21: retaken with build 38 and saved**, with the owner's approval (it waits in Publishing
overview with the build). The cash-rewards question is answered **No** after all: production has
referrals and promo codes switched off and a referral rate of 0 in Nigeria and Rwanda, so nothing
pays a reward in cash. **Retake it with Yes before referrals are switched on.** *Digital purchases*
is now **Yes**: Meet's plans and boosts are Play products (HANDOVER §8 item 8), although Meet is off
on production for now. Every other answer is the 3 December one. Result: IARC 3+, ESRB Everyone,
PEGI 3, USK all ages, with *Users Interact*, *Shares Location* and *In-App Purchases*; Brazil's
ClassInd went from all ages to 14+ (Suskii is not distributed there). The target audience stays 18
and over.

| Question (by meaning; the console's wording is `VERIFY-IN-RESEARCH`) | Answer | Why |
|---|---|---|
| Category | All other app types (unchanged) | |
| Does the app offer cash rewards, cash prizes or anything of monetary value as a reward? | **No** (was Yes; **Yes again with the in-app build if referral commissions pay out in cash**, ADR-0051) | No referral reward or payout exists while payment is direct (ADR-0025). Revisit if referral payouts return (OD-12) |
| Can users interact or exchange content with other users, including strangers? | **Yes** | Meet chat, likes, statuses, game answers; errand chat |
| User-generated content or social features? | **Yes** | Meet profiles, photos, statuses, prompts |
| Does the app share the user's location with other users? | **Yes** | Meet shows a distance band and an area name, which discloses approximate location; errands show a provider's live position to the customer |
| Digital purchases? | **No** in M1 | Cowries and VIP are M2 (`meet.purchases`, `meet.vip` stay off) |
| Random items (loot boxes) or simulated gambling? | **No** | The daily surprise is M2, free, perks only, odds shown (D7) |
| Real gambling, stakes or prizes? | **No** | Games start with no stake and give no prize |
| Violence, sexual content, profanity, drugs in the app's own content? | **No** | The app's own content has none; user content is moderated by filter and reports |

Expected result: the *Cash rewards* descriptor and the German *Gambling with cash payouts* go;
*Users Interact* and *Shares Location* appear as interactive elements. Ratings may come down from
18+ in some regions. **That does not change who can use the app**: the target audience stays 18+
only and Restrict Minor Access is ticked, so record the new certificate in RB-15 §3.4 and do not
try to push the rating back up with untrue answers.

## 4. Data safety (additions for Meet)

The full form, and what was saved before, is [play-data-safety.md](play-data-safety.md). For Meet,
add these. Nothing is *shared*: other members see what the person chose to put on their profile
(user-initiated), and Supabase and Google Cloud process as service providers.

| Data type | Collected | Optional | Purposes | What |
|---|---|---|---|---|
| Personal info → Other info | Yes | Optional (only if the person uses Meet; the date of birth is required to enter Meet, and Meet itself is optional) | App functionality; Account management; Fraud prevention, security and compliance | Date of birth (age check; never stored for someone under 18); gender (optional) |
| Personal info → Sexual orientation | Yes | Optional | App functionality | The optional "show me" preference (OD-38). Declared conservatively: it can imply orientation. Never shown to anyone |
| Photos and videos → Photos | Yes (already declared) | Optional | add App functionality; Fraud prevention, security and compliance | Meet profile and status photos; the optional verification selfie, deleted 30 days after the decision |
| Messages → Other in-app messages | Yes (already declared) | Optional | App functionality | add Meet chat |
| App activity → App interactions | Yes | Optional | App functionality | Likes, winks, matches, reactions, game answers |
| App activity → Other user-generated content | Yes (already declared) | Optional | App functionality | add bio, prompts, statuses |
| Location → Approximate location | Yes (already declared) | Optional | App functionality | add the Meet area: a cell about 5 km across and the nearest city |
| Location → Precise location | Yes (already declared) | Optional | App functionality | add: the Meet area is computed from one position the app sends, and the exact point is not stored |

Deletion: unchanged URL `https://suskiierrand.com/en/delete-account`, which now names Meet, and
deleting just the Meet profile is possible in the app (partial deletion: **Yes**, from 1.5.0).

## 5. Store listing

- Allowed Meet line (meet-copy-rules.md): "Meet new people nearby, adults 18+, private chat and
  group meet-ups". Do **not** write "verified photos": photos are approved automatically, and the
  verified badge needs a person to review a selfie, which nobody can do while there are no admin
  accounts.
- Never "earn", "money", "gifts for dates", "sugar", "sponsor" or "discreet affairs".
- Screenshots: illustrative imagery only, never fixture faces presented as members.

## 6. Prominent disclosure

The Meet area permission is the existing location permission. The app shows its own disclosure
before asking (design §8.10 item 7); nothing to enter in the console.

## Owner steps, in order

0. **Prerequisite.** The auto-approve pull request (`feat/meet-public-auto-approve`, ADR-0031) is
   merged and its migration `20261202120000` is applied to the testers' sandbox. The pages say
   photos appear without a person looking at them first, which is false until then. Do not deploy
   the pages (step 4) before this.
1. Create `childsafety@suskiierrand.com` in Cloudflare Email Routing and forward it to the owner's
   inbox, the way `support@` is set up (`infra/web/README.md`). Send a test message and confirm it
   arrives. Do this before step 7: Play may write to the address.
2. App content → Target audience and content: tick **Restrict Minor Access** and save (section 2).
   The child-safety page says Google Play keeps the app from people it knows are under 18, which is
   only true once this is saved.
3. **Make reports reachable.** The section 1 self-certifications promise removal, suspension and
   reporting, which need an admin. Create the owner's own admin account (RB-08 §0 step 1: an email
   account, then `INSERT INTO public.admin_users ... ARRAY['super_admin']`), sign in to the admin
   console and enrol TOTP. Nothing emails anyone when a child-safety report arrives, so also check
   once a day (SQL editor):
   ```sql
   SELECT id, reason_code, subject_kind, subject_profile_id, created_at
   FROM public.meet_reports
   WHERE reason_code IN ('child_safety', 'underage') AND status = 'open'
   ORDER BY created_at;
   ```
   Any row is RB-17 §4, the same day.
4. Deploy web-marketing (`web-deploy`), then open
   `https://suskiierrand.com/en/legal/child-safety` and `/en/legal/meet-guidelines` from a phone
   that is not signed in to anything. Both must load.
5. Apply this pull request's migration on the live backend (the SQL in the pull request body).
   With ADR-0031 applied, `csae_page_live` and `meet_guidelines_page_live` then answer themselves
   from these rows; tick only `childsafety_contact_live` by hand.
6. Optional, to know whether the integrity line on the page bites: an `unevaluated` verdict (no
   Play Integrity credentials) lets a phone through.
   ```sql
   SELECT integrity_verdict ->> 'status' AS status, count(*) FROM public.user_devices GROUP BY 1;
   ```
7. Play Console → App content → Child Safety Standards: section 1 of this file.
8. App content → Content ratings → retake: section 3. Save the new certificate's ratings into
   RB-15 §3.4.
9. App content → Data safety: section 4.
10. Main store listing: section 5.
11. Send these changes for review together with the 1.5.0 build.
