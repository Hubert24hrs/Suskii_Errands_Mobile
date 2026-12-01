# Play Console: Suskii Meet declarations

| | |
|---|---|
| Owner | Claude Code (answers); the owner enters them in Play Console |
| Date | 2026-12-01 |
| For | App 1.5.0 (Suskii Meet v5, M1), public in Nigeria and Rwanda (owner decision 2, 2026-12-01) |
| Related | Meet v5 design §8.1, §8.10, §8.11; [play-data-safety.md](play-data-safety.md); [meet-copy-rules.md](meet-copy-rules.md); RB-15 §3.4; RB-17; OD-37, OD-38, OD-42 |
| Status | **Draft answers.** The account holder is responsible for what Play Console says (RB-15, client action 26). Counsel has not reviewed the legal points (OD-42) |

Every answer below is written from what the code does on `main` after this pull request, with
photos approved automatically (owner decision 1, 2026-12-01, superseding OD-41). Where Play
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
| What the page must do [V: help article answer/14747720] | Load without errors, be publicly reachable, mention CSAE or child safety, and name the app or developer as on Play. The page names **"Suskii Errands"** in its first line, prohibits CSAE explicitly, and is in the site footer and sitemap |
| In-app mechanism for user feedback | **Yes.** Suskii Meet → Safety centre → *Report a child-safety concern* (no subject needed, `meet_report` with subject `none` and reason `child_safety`), plus *Report* on every Meet profile, photo, status, message and game answer with the reasons *Under 18* and *Child safety*. Reporting never leaves the app |
| Addresses CSAM (self-certification) | **Yes.** On actual knowledge: an automatic discovery hold on the reported profile (`child_safety_report` / `underage_report`, OD-49), removal of the content, evidence preserved in restricted storage, a permanent ban with the phones barred (`meet_banned_devices`), per RB-17 |
| Complies with child safety laws (self-certification) | **Yes**, including a process to report confirmed CSAM to NCMEC (the policy's own example) or the relevant regional authority. Today that process is RB-17: preserve, ban, and escalate to the owner the same day, who reports to NCMEC's CyberTipline (`report.cybertip.org`) and to the authority counsel names for Nigeria and for Rwanda (OD-42, `VERIFY-IN-RESEARCH`) |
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

So the retake answers **No** to the cash rewards question. Play shows the questionnaire again when
Meet's answers change, so make both changes in the same retake.

| Question (by meaning; the console's wording is `VERIFY-IN-RESEARCH`) | Answer | Why |
|---|---|---|
| Category | All other app types (unchanged) | |
| Does the app offer cash rewards, cash prizes or anything of monetary value as a reward? | **No** (was Yes) | No referral reward or payout exists while payment is direct (ADR-0025). Revisit if referral payouts return (OD-12) |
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
| Personal info → Other info | Yes | Required to use Meet | App functionality; Account management; Fraud prevention, security and compliance | Date of birth (age check; never stored for someone under 18); gender (optional) |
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

1. Create `childsafety@suskiierrand.com` in Cloudflare Email Routing and forward it to the owner's
   inbox, the way `support@` is set up (`infra/web/README.md`). Send a test message and confirm it
   arrives. Do this before step 4: Play may write to the address.
2. Deploy web-marketing (`web-deploy`), then open
   `https://suskiierrand.com/en/legal/child-safety` and `/en/legal/meet-guidelines` from a phone
   that is not signed in to anything. Both must load.
3. Run the readiness SQL in the pull request body on the live backend.
4. Play Console → App content → Child Safety Standards: section 1 of this file.
5. App content → Target audience and content: tick Restrict Minor Access.
6. App content → Content ratings → retake: section 3. Save the new certificate's ratings into
   RB-15 §3.4.
7. App content → Data safety: section 4.
8. Main store listing: section 5.
9. Send these changes for review together with the 1.5.0 build.
