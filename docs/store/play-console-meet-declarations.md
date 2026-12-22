# Play Console: Suskii Meet declarations

| | |
|---|---|
| Owner | Claude Code (answers); the owner enters them in Play Console |
| Date | 2026-12-01, brought up to date for app 1.6.0 on 2026-12-22 |
| For | App 1.5.0 (Suskii Meet v5, M1), public in Nigeria and Rwanda (owner decision 2, 2026-12-01). From app 1.6.0 Meet is open to every adult in both countries on production (OD-82) |
| Related | Meet v5 design §8.1, §8.10, §8.11; [play-data-safety.md](play-data-safety.md); [meet-copy-rules.md](meet-copy-rules.md); RB-08 *Phase B*; RB-15 §3.4; RB-17; ADR-0065; OD-37, OD-38, OD-42, OD-82 |
| Status | **Draft answers.** The account holder is responsible for what Play Console says (RB-15, client action 26). Counsel has not reviewed the legal points (OD-42) |

Every answer below is written from what the code does. Since 2026-12-22 that includes the photo
check: Google Cloud Vision looks at every Meet photo before another member can see it, and one it
stops, or could not look at, waits for a member of staff (ADR-0065; it replaces the approval at
upload of 2026-12-01, ADR-0031). The answers are true when *Phase B* of
[RB-08](../runbooks/RB-08-country-go-live.md) has reached the opening of Meet: follow the Owner steps
in order. Where Play Console's exact wording was not read on the day, the answer is marked
`VERIFY-IN-RESEARCH`: read the question in the console and answer it by the rule given, not by
matching the words.

Enter the declarations **before** the 1.6.0 build is sent for review, in one submission with it,
so the review sees the feature and the declarations together.

## 1. Child Safety Standards (App content)

Google Play's Child Safety Standards policy applies to apps in the Social and Dating categories
and to anonymous and random chat apps [V: Play Developer Policy Center, "Child Safety Standards
policy", support.google.com/googleplay/android-developer/answer/9878809, read 2026-12-01]. Meet is
a dating and social feature, so the declaration is completed whatever category the listing uses.
If App content does not show a Child Safety Standards section while the app is in *Lifestyle*
(it did not on 2026-12-22), complete it anyway once it appears, and do not change the category to
make it appear: the app's main purpose is still errands.

| Play Console item | Answer |
|---|---|
| Published standards: URL | `https://suskiierrand.com/en/legal/child-safety` |
| What the page must do [V: help article answer/14747720] | Load without errors, be publicly reachable, mention CSAE or child safety, and name the app or developer as on Play. The page names **"Suskii : Errands & Meet"** in its first line (renamed with the Play listing on 2026-12-08, ADR-0044, and deployed once Play has approved the name), prohibits CSAE explicitly, and is in the site footer and sitemap |
| In-app mechanism for user feedback | **Yes.** Suskii Meet → Safety centre → *Report a child-safety concern* (no subject needed, `meet_report` with subject `none` and reason `child_safety`), plus *Report* on every Meet profile, photo, status, message and game answer with the reasons *Under 18* and *Child safety*. Meet-ups and errands have it too, with the same two reasons. Reporting never leaves the app |
| Addresses CSAM (self-certification) | **Yes.** On actual knowledge: an automatic discovery hold on the reported profile (`child_safety_report` / `underage_report`, OD-49), removal of the content, evidence preserved in restricted storage, a suspension with the phones barred (`admin_meet_suspend`, `meet_banned_devices`), per RB-17. A permanent ban needs a second admin to approve it (`admin_meet_approve_ban`), so the published page says "suspend" until two admins exist. Staff do all of this in the console's *Meet safety* page, and a child-safety report that nobody has taken sets off the safety alarm (RB-17 section 1). **This Yes assumes Owner steps 3 and 12 are done before anybody can use Meet** |
| Complies with child safety laws (self-certification) | **Yes** (again assuming Owner steps 3 and 12), including a process to report confirmed CSAM to NCMEC (the policy's own example) or the relevant regional authority. Today that process is RB-17: preserve, ban, and escalate to the owner the same day, who reports to NCMEC's CyberTipline (`report.cybertip.org`) and to the authority counsel names for Nigeria and for Rwanda (OD-42, `VERIFY-IN-RESEARCH`) |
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
promo codes switched off and a referral rate of 0 in Nigeria and Rwanda, so nothing pays a reward in
cash. From 1.6.0 people can share and enter referral codes (OD-85), still at a rate of 0, so the
answer stays No. **Retake it with Yes before a cash reward (a rate above 0) is switched on.** *Digital
purchases* is now **Yes**: Meet's plans and boosts are Play products (HANDOVER §8 item 8), and Meet opens on
production with 1.6.0 (OD-82). Every other answer is the 3 December one. Result: IARC 3+, ESRB Everyone,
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
(user-initiated), and Supabase and Google Cloud process as service providers. From 1.6.0 that
includes Google Cloud Vision, which gets each Meet photo without its hidden data, a name or an
account, and does not keep it (ADR-0065).

| Data type | Collected | Optional | Purposes | What |
|---|---|---|---|---|
| Personal info → Other info | Yes | Optional (only if the person uses Meet or a meet-up: the date of birth is required to enter Meet and, once Meet is open, to host or join a meet-up, and both are optional) | App functionality; Account management; Fraud prevention, security and compliance | Date of birth (age check; never stored for someone under 18); gender (optional) |
| Personal info → Sexual orientation | Yes | Optional | App functionality | The optional "show me" preference (OD-38). Declared conservatively: it can imply orientation. Never shown to anyone |
| Photos and videos → Photos | Yes (already declared) | Optional | add App functionality; Fraud prevention, security and compliance | Meet profile and status photos; the optional verification selfie, deleted 30 days after the decision |
| Messages → Other in-app messages | Yes (already declared) | Optional | App functionality | add Meet chat |
| App activity → App interactions | Yes | Optional | App functionality | Likes, winks, matches, reactions, game answers |
| App activity → Other user-generated content | Yes (already declared) | Optional | App functionality | add bio, prompts, statuses |
| Location → Approximate location | Yes (already declared) | Optional | App functionality | add the Meet area: a cell about 5 km across and the nearest city |
| Location → Precise location | Yes (already declared) | Optional | App functionality | add: the Meet area is computed from one position the app sends, and the exact point is not stored |

Deletion: unchanged URL `https://suskiierrand.com/en/delete-account`, which now names Meet, and
deleting just the Meet profile is possible in the app (partial deletion: **Yes** wherever Meet is
open). **The form saved on 2026-12-21 says No**, because Meet was closed on production then. Meet opens
there with 1.6.0, so change it to Yes before 1.6.0 is sent for review.

## 5. Store listing

- Allowed Meet line (meet-copy-rules.md): "Meet new people nearby, adults 18+, private chat and
  group meet-ups". Do **not** write "verified photos": the check looks for nudity and violence, not
  at who is in the photo. The verified badge is something else: a person compares a selfie with the
  profile, and only for members who ask.
- Never "earn", "money", "gifts for dates", "sugar", "sponsor" or "discreet affairs".
- Screenshots: illustrative imagery only, never fixture faces presented as members.

## 6. Prominent disclosure

The Meet area permission is the existing location permission. The app shows its own disclosure
before asking (design §8.10 item 7); nothing to enter in the console.

## Owner steps, in order

For app 1.6.0 (2026-12-22). They belong inside *Phase B* of
[RB-08](../runbooks/RB-08-country-go-live.md), which has the order of the whole release. The steps for
1.5.0 are in this file's history.

0. **Prerequisite.** Production runs the release, with ADR-0065's migration and the media worker that
   goes with it. From then on no Meet photo appears unless the check has passed it or a person has
   approved it, which is what the pages say. Do not deploy the pages (step 4) before this.
1. **Done 2026-12-22:** a test message to `childsafety@suskiierrand.com` arrived in the inbox the owner
   reads (`infra/web/README.md`). Play may write to the address.
2. **Saved 2026-12-22:** App content → Target audience and content, **Restrict Minor Access**
   (section 2). It is in force once Google has reviewed the change, which goes with 1.6.0. The
   child-safety page says Google can stop people it knows are under 18, which is true from then.
3. **Make reports reachable.** The section 1 self-certifications promise removal, suspension and
   reporting, which need a person and an alarm:
   - a super admin or Meet moderator with an authenticator app opens *Meet safety* in the console;
   - the alarm comes later, on the day of the release: step 12;
   - somebody looks at the reports every day anyway (RB-01, *The queues, every day*). If the console
     cannot be opened, this shows the urgent ones (SQL editor):

     ```sql
     SELECT id, reason_code, subject_kind, subject_profile_id, created_at
     FROM public.meet_reports
     WHERE reason_code IN ('child_safety', 'underage') AND status = 'open'
     ORDER BY created_at;
     ```

     Any row is RB-17 §4, at once.
4. Deploy web-marketing (`web-deploy`), then open
   `https://suskiierrand.com/en/legal/child-safety` and `/en/legal/meet-guidelines` from a phone
   that is not signed in to anything. Both must load.
5. Tick the items of the opening checklist whose check was just made, each with a note (console,
   *Meet safety*, *Opening checklist*; RB-08, *Opening Suskii Meet to everyone*). `csae_page_live` and
   `meet_guidelines_page_live` are ticked by hand after step 4, and count only while the two pages are
   published in the database for every open country.
6. (Not needed any more: the child-safety page does not mention the phone's integrity check.)
7. Play Console → App content → Child Safety Standards: section 1 of this file, if the section is
   shown.
8. App content → Content ratings: section 3. **Saved 2026-12-21**, nothing left to do while no cash
   reward is paid.
9. App content → Data safety: section 4. **Change the partial-deletion answer to Yes.**
10. Main store listing: section 5. The description in
    `apps/mobile/fastlane/metadata/android/en-US/full_description.txt` names Suskii Meet; the owner
    approves the words.
11. Send these changes for review together with the 1.6.0 build (RB-08, line b).
12. **Before *Publish*, the alarms watch production** (RB-08, line e). The safety alarm goes off while a
    child-safety report waits for somebody to take it, and again if it is left past its two hours (RB-17
    section 1). It cannot be done earlier: until that day the alarms watch the backend that the public
    app uses. Meet stays closed, and nothing is published, until it is done.
