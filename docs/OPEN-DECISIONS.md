# Open Decisions Register

Canonical list of decisions the client (or counsel) still owes the build. The spec requires these to be listed in **every phase checkpoint** until they are resolved, with the stated default implemented behind admin configuration in the meantime.

**Keep this file updated.** When a decision is resolved: set Status to `Resolved`, record the date and the answer, and link the ADR that implements it. Never delete a row.

Legend — **Status:** `Open` (awaiting an answer) · `Proposed` (Claude Code recommends the default; silence means we build the default) · `Resolved`. **Needed by:** the phase that cannot proceed correctly without it.

## From the spec (OD-01 … OD-08)

| ID | Topic | Default we are building | Status | Owner | Needed by |
|---|---|---|---|---|---|
| OD-01 | Who funds the 2.5% referral commission | Platform funds it from its 12.5%, so provider earnings are unaffected. **Built 2026-09-22** as money-flows 1c's `platform_referral_expense` line: the provider's 84.60 is identical with or without a referral, and `35_referrals_test.sql` asserts it. Answering the alternative means changing one posting | Resolved (2026-10-12) | Client | Phase 5 (money) |
| OD-02 | Referral commission duration | Lifetime of the referred account, with an admin-configurable cap per country and campaign. **Built 2026-09-22** as `referrals.expires_at` plus the `referral.duration_months` and `referral.max_earned_minor` remote-config keys, both defaulting to no cap. An answer is an UPDATE, not a migration | Resolved (2026-10-12) | Client | Phase 5 |
| OD-03 | Both sides of a job were referred by different people | Each referrer earns 2.5% of net, max 5% per job. **Built 2026-09-22** as `referral.max_referrers_per_job`, default 2 | Resolved (2026-10-12) | Client | Phase 5 |
| OD-04 | Shopping errands: item cost handling | Prepaid item float as a separate non-commissionable line, released against a receipt; gateway fee passed to the customer. **Sub-question (2026-09-16):** receipt total above the float — proposed: never charged automatically; the provider requests a top-up the customer approves in-app, otherwise the difference goes to the dispute path | Resolved (2026-10-12) | Client | Phase 3 (requests), Phase 5 |
| OD-05 | Insurance / damage and loss cover | No insurer at launch; declared value, claims inside disputes, insurer-ready hooks | Resolved (2026-10-12) | Client | Phase 4 |
| OD-06 | Commission rate | 12.5%, configurable per country. **Superseded 2026-12-05: 10%** (owner, ADR-0034) | Resolved (2026-12-05) | Client | Phase 5 |
| OD-07 | Countries live on launch day | Nigeria first; others as their packs are verified | Resolved (2026-10-12) | Client | Phase 1 (contracts), Phase 10 |
| OD-08 | Gateway fee on refunds | Platform absorbs it for fault-free cancellations; deducted for late customer cancellations | Resolved (2026-10-12) | Client | Phase 5 |

## Raised by Phase 0 research and Phase 1 planning (OD-09 … OD-25)

| ID | Topic | Proposed default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-09 | Police-clearance recency and renewal | Accept certificates issued within 6 months; re-verify every 12 months; per-country override | Proposed | Client + counsel | Phase 4 | REPORT §5 — Nigeria costs ₦30,000 and is valid 3 months |
| OD-10 | Who pays payout transfer fees | Provider, shown in the withdrawal preview; platform absorbs small referral payouts. **Resolved 2026-12-05: the platform pays every gateway fee, collection and transfer** (owner: "Suskii absorbs it", ADR-0034) | Resolved (2026-12-05) | Client | Phase 5 | REPORT §3.1 — ₦10–50, KSh 100, GH₵10 per transfer |
| OD-11 | Role of Stripe | Africa: Flutterwave primary + Paystack secondary. Stripe Connect only where a Suskii entity is in US/UK/EEA/CA/CH | Resolved (2026-10-12) | Client | **Phase 1 (contracts)** | REPORT §3.3 — Stripe cannot pay African connected accounts |
| OD-12 | Operating entity and funds-holding model per country | Gateway merchant balance + limited payment-collection-agent terms; ZA TPPP registration; counsel sign-off before `live` | Proposed | Client + counsel | **Phase 1**, blocking Phase 5 | REPORT §3.4; ADR-0002 |
| OD-13 | Ongoing selfie-check frequency | On-device liveness daily; vendor 1:1 check weekly and on risk triggers | Resolved (2026-10-12) | Client | **Phase 1**, blocking Phase 4 | cost-model.md — ~$200k/month at 1M MAU if vendor-daily |
| OD-14 | Wave-1 countries | NG live; KE, GH, ZA, UG beta. **Resolved 2026-12-09 (owner, in writing, risk accepted): open GH, KE, UG and ZA, and Côte d'Ivoire with them, first on staging and then on the live app**, on Rwanda's terms but paying in the app through Flutterwave. Built as `20261210130000_wave1_country_packs`, each `disabled` with an empty gap list; `beta` and `live` are the admins' approval (RB-08). Rwanda was opened 2026-12-01 (ADR-0029) | Resolved (2026-12-09) | Client | Phase 1 | ADR-0001; [ADR-0048](adr/0048-wave-1-countries-open-on-rwandas-terms.md) |
| OD-15 | Hosting and data residency | Supabase EU (London provisional) + vendor-side biometrics; costed African self-host fallback | Proposed | Client + counsel | Phase 2 | ADR-0008; REPORT §10, §11 |
| OD-16 | Swahili / Luganda for KE and UG | English only at launch in KE/UG; Swahili in V1.2 | Proposed | Client | Phase 1 (l10n scope) | REPORT §2 |
| OD-17 | Nigerian Pidgin voice concierge | Ship Pidgin voice only if it passes the S-08 eval gate; otherwise Pidgin text + English voice | Superseded (2026-12-01): moot, the platform is English only ([ADR-0032](adr/0032-english-only.md)); reopens with Pidgin | Client | Phase 7 | REPORT §6.2 — Live API does not list `pcm` |
| OD-18 | Tax on referral payouts | Ledger supports per-country withholding and annual statements; tax counsel rules per country | Proposed | Client + counsel | Phase 5 | REPORT §3.5 |
| OD-19 | Who receives a cancellation fee | Provider, net of commission, when the customer cancels after the provider committed or travelled; platform keeps nothing extra. The spec says fees depend on state and time but not who receives them | Resolved (2026-10-12) | Client | Phase 5 (money) | [money-flows.md](plan/money-flows.md) scenario 5a |
| OD-20 | Pidgin evaluation data | Client recruits and pays native Nigerian Pidgin speakers (with recorded consent) to write and review 150 text conversations and record 40 voice tasks across 10+ speakers; Suskii owns the data | Superseded (2026-12-01): moot while the platform is English only ([ADR-0032](adr/0032-english-only.md)); the first step if Pidgin returns | Client | Phase 7 (blocks S-07 Pidgin half and S-08) | [ai-design.md](plan/ai-design.md) §8.1; R-03 |
| OD-21 | AI moderation outage behaviour | Fail open with deterministic rules still enforced: requests and reviews publish into an async review queue, chat delivers; alert after 5 minutes. Alternative is fail closed (publishing blocked while moderation is down). **Built to this default in Phase 4 (2026-09-21)**, earlier than planned, because the deterministic half of it is what the moderation rules are: a `block`-severity term refuses a request, everything else publishes and queues. Reversing it to fail closed is a change to `private.moderate_text` and its three triggers, not a configuration flip | Proposed | Client | Phase 7 | [ai-design.md](plan/ai-design.md) §6.6 |
| OD-22 | Session lifetime | Customers and providers: no time-box, inactivity timeout 30 days (re-verification for money actions is handled per action, SH-38). Admin console: time-box 12 hours, inactivity 30 minutes (spec: admin session timeouts; PRD AD idle expiry). Supabase applies one setting per project and only on Pro plans and up, so the admin limits need a separate check in the admin app or a separate project. **Admin half decided 2026-12-18** (owner, security pass): staff powers end 12 hours after the last TOTP code and the moment the session is revoked, checked in the database on every staff call (`private.admin_session_is_live`, `…20261218160000`); web-admin signs out on the same 12 hours. Customer and provider lifetimes remain the client's | Proposed | Client | Phase 2 (before the first shared environment) | supabase.com/docs/guides/auth/sessions (checked 2026-09-17) |
| OD-23 | Price guardrails per country and category | The country packs' `pricing.guardrails` as they stand, which the packs themselves mark as placeholders: NG only, five categories, hard maximum enforced server-side on every offer and counter, soft band advisory in the app. A category with **no** row has no hard cap, so today seven of Nigeria's twelve categories are uncapped and the other four countries are uncapped entirely. Calibrate with pilot data before launch; a hard cap is a fraud control, not a pricing opinion | Proposed | Client | Phase 3 (built), before the first live country | `docs/research/country-packs/NG.yaml` `pricing.guardrails` (`_status`: assumption); offer state machine, pricing guardrails |
| OD-24 | Restricted items and prohibited services — counsel sign-off | The union of the five country packs' `restricted.*` lists, as `prohibited_items` rows: a `block` action only where the term cannot mean anything else (firearms, explosives, named narcotics, human remains, ivory, trade in identity documents, sex work, exam impersonation, forgery, armed security), a `hold` for everything ambiguous. Every pack tags `restricted: assumption`, so **every rule is `[A]`** and none has been read by a lawyer. The terms themselves are ops-editable data, not code | Open | Counsel | Before the first live country | `docs/research/country-packs/*.yaml` `restricted.*` (`_status`: assumption); [ai-design.md](plan/ai-design.md) §6 and §8 |
| OD-25 | What follows a confirmed fraud flag | Nothing automatic. The risk engine raises flags and a reviewer confirms or clears them; suspension, payout holds and account closure stay separate, explicit, audited decisions. The alternative — automatic suspension above a score — is faster and costs somebody their week's income for a coincidence of device fingerprints. Thresholds are in `remote_config` (`risk_*`) and are ours to tune; the enforcement policy is the client's | Resolved (2026-10-12) | Client | Phase 5 (money makes the consequences real) | Spec, "Rule-based risk engine"; [threat-model.md](plan/threat-model.md) rows 37, 38, 159; [erd.md](plan/erd.md) §7 |

## Raised by the store-readiness work (OD-26 … OD-28, 2026-09-28; OD-29, 2026-10-26)

| ID | Topic | Proposed default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-26 | The application id on both stores | `com.suskiierrands.app`, with `.dev` / `.staging` suffixes for the other environments. It cannot be changed after the first upload to either store, and the two ids the template left (`com.suskiierrands.suskii_mobile`, `com.suskiierrands.suskiiMobile`) differ and the first is not a valid iOS bundle id | Proposed | Client | Before the first store upload (RB-15 action 17) | [ADR-0017](adr/0017-store-identity-and-release-signing.md) |
| OD-27 | Tracking the provider while the app is in the background | Foreground only: the provider's position is published while the job screen is open, and not when the phone is locked or another app is in front. Background tracking needs an Android foreground service of type `location` and the iOS location background mode, each with its own store declaration and review (Play precise-location declaration enforced 27 Jan 2027), and changes what the privacy policy says. The customer's map goes still when the provider leaves the app | Proposed | Client | Before launch | [ADR-0009](adr/0009-location-transport.md); REPORT §10 [V]; RB-15 §6 |
| OD-28 | Minimum age, store audience and age rating | Adults only (18+) for both customers and providers; Play target audience 18+, not designed for children; answer Apple's age-rating questions accordingly (user-generated content and chat with strangers, moderated). Counsel confirms per country with the terms (OD-24) | Proposed | Client + counsel | Store submission | RB-15 action 26 |
| OD-29 | Play developer account type before payments go live | Register the business (CAC), get a free D-U-N-S number, open an **organisation** Play developer account and transfer the app to it before any build takes payments. Google rejected the first submission because a personal account declared a financial feature (2026-10-25, RB-15); the same registration unblocks the gateway merchant accounts (OD-12, client action 4) and a branded SMS sender ID (Termii needs a CAC certificate). Until then the app declares no financial features and must not ship payments on Play | Proposed | Client | Before payments are enabled in a Play build | RB-15; `docs/store/play-data-safety.md`; [Play Console Requirements](https://support.google.com/googleplay/android-developer/answer/10788890) [V] |

## Raised by the launch route (OD-30 … OD-36, 2026-11-21)

Google granted production access on 2026-11-21. The owner, answering for the client, chose the
direct-payment route the same day ([ADR-0025](adr/0025-direct-payment-launch.md)). OD-30 … OD-34 are
their answers. OD-35 is a default Claude Code took so the build could continue, and can change
without rework; OD-36 is needed on launch day.

**2026-12-15: the owner removed direct payment** ([ADR-0051](adr/0051-in-app-payment-only.md)): errands
are paid only in the app, through the Flutterwave checkout, with the money held until the errand is
done. OD-30, OD-32 and OD-35 are superseded, and so is the direct-payment half of OD-34. Their rows
are kept below as the record of what was decided on 2026-11-21. OD-31, OD-33 and OD-36 are unaffected.

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-30 | How customers pay at launch | **Directly to the provider**, cash or transfer, on completion. Confirm hire replaces Pay; payments, tips, promos, refunds, disputes and the wallet are off. **Superseded 2026-12-15 (owner): in the app only**, through the Flutterwave checkout. The money is held and the provider is paid out after completion. No country may run direct | **Decided** 2026-11-21 (owner); **Superseded** 2026-12-15 by ADR-0051 | Client | Launch | ADR-0025; `…20261121120000_direct_payment_mode`; ADR-0051; `…20261215130000_remove_direct_payment` |
| OD-31 | Sign-in at launch | **Email and Google only**; phone sign-in waits for an SMS provider (Termii needs CAC for a "Suskii" sender, and charges per message) | **Decided** 2026-11-21 (owner) | Client | Launch | `config.client.sign_in_methods`; `country_pack_gaps` |
| OD-32 | Shopping errands without in-app payment | **Allowed with a goods cap** the customer sets; the provider records the receipt before marking the job done; the customer repays it with the agreed price. A provider can lose up to the cap. **Superseded 2026-12-15**: shopping runs on the prepaid item float (OD-04). The provider files the receipt in the app before marking the job done, the customer approves it (or the server does after its window), and a top-up above the float is never charged without the customer's yes. `record_goods_receipt` is dropped. `requests.item_float_minor` is now the prepaid float | **Decided** 2026-11-21 (owner); **Superseded** 2026-12-15 by ADR-0051 | Client | Launch | `record_goods_receipt` (dropped); `requests.item_float_minor`; ADR-0051 D4; OD-72 |
| OD-33 | Production database plan | **Supabase Free**: at launch the testers' sandbox (`slfbtdwzoijgzqszfufp`) is shut down and the production project takes its slot; upgrade later. No Supabase daily backups on Free, so the backup worker (`services/workers`) carries that | **Decided** 2026-11-21 (owner) | Owner | Launch | RB-15 §3.4; RB-14 |
| OD-34 | Terms of service before counsel | **Publish the draft now**, updated for direct payment; counsel reviews afterwards (as the privacy policy was, 2026-10-25). **2026-12-15: the "updated for direct payment" half is superseded** (ADR-0051). The published terms still describe direct payment, and deliberately so: they must match the live app until the cut-over (ADR-0051 D5). A draft rewritten for in-app payment goes to counsel and is published with the cut-over release. Publishing before counsel's review still stands | **Decided** 2026-11-21 (owner); direct-payment part **superseded** 2026-12-15 | Owner; counsel | Launch; the rewritten terms by the cut-over | OD-12; ADR-0051 |
| OD-35 | Revenue while payments are off | Free for everyone; no fee of any kind. **Superseded 2026-12-15**: payments are never off now. Revenue is the 10% commission (ADR-0034) and the 5% service charge (ADR-0040), in every country | Proposed (default taken); **Superseded** 2026-12-15 by ADR-0051 | Client | Before charging anything | ADR-0025; ADR-0051 |
| OD-36 | Who signs Nigeria's go-live | Three admin accounts with two-factor sign-in: one proposes, two approve (RB-08) | Open | Owner | Launch day | RB-08 |


### Store release — client actions

Everything the stores need from the client is listed, with what to hand over, in
[RB-15 §1](runbooks/RB-15-store-release.md#1-client-actions--nothing-ships-until-these-are-done):
the Play Console and Apple Developer accounts (action 9), the app id (OD-26), the domain (I-2), brand
artwork, the Android upload key and Play service account, the App ID capabilities and an App Store
Connect API key, the privacy policy and terms, a review sign-in number, the store questionnaires,
and a Firebase project for push. None has started. **Signing material is never committed and never
sent to anyone**: it goes straight into the GitHub environment's secrets.

## Raised by Meet v5 (OD-37 … OD-53, 2026-11-26)

The owner's spec v5 for Suskii Meet, with its binding decisions of 2026-11-25, is built to
[`docs/plan/meet-v5-design.md`](plan/meet-v5-design.md) and recorded in
[ADR-0026](adr/0026-meet-v5-social-layer.md) (the social layer, D1–D25),
[ADR-0027](adr/0027-cowries-sealed-spend-only-economy.md) (Cowries) and
[ADR-0028](adr/0028-play-billing-verification-rtdn-clawback.md) (Play Billing). Where the plan chose
safety over the spec or the 2026-10-24 parity rule, each choice carries a decision below. Defaults
are what the build ships. Meet can open to testers before these are answered, but the database
refuses to switch it on for anyone else until its milestone's readiness checklist is complete, and
that checklist includes counsel's answers to OD-37, OD-38 and OD-42 (M1) and OD-44 (M2).

**Owner decisions recorded with this section.** These are answers, not open questions:

| Decision | Answer | Date | Recorded in |
|---|---|---|---|
| What gifts give | **Status, not cash.** Gifts raise the receiver's popularity, XP and card progress. Cowries are spend-only for everyone, purchased or free, and never withdrawable, transferable or exchangeable. Never framed as payment for attention, company or meetings | 2026-11-25 (owner) | ADR-0027; design §5.12 |
| Cash-out | **Not built.** There is no Earnings balance, conversion or withdrawal. It could return only after counsel review and an organisation Play account (OD-29) | 2026-11-25 (owner) | ADR-0027 |
| Today's group meet-ups | **Stay, as the Events tab** inside the Meet shell. The meetup backend (tables, RPCs, enums, `ERR_MEETUP_*`) is not renamed, because the public app 1.4.0 calls it | 2026-11-25 (owner) | ADR-0026 D12; ADR-0020 |
| Purchases | **Build Google Play Billing now**: packs are consumables, VIP is a subscription, server verification, RTDN and voided-purchase clawback, all behind server flags that stay off until the payments profile is fixed and the products exist | 2026-11-25 (owner) | ADR-0028 |
| Who builds Meet | **Claude Code builds every Meet v5 PR**, frontend included (app, website, admin console), logging each in `HANDOFF.md` | 2026-11-26 (owner) | ADR-0026; design §1.6 |
| Meet photos and access | **Photos are approved automatically** once processed ("I want the photos to be auto approved (no admin required)"); **Meet is public for everyone** in Nigeria and Rwanda, not testers only ("everyone should access it"), once the readiness checklist is complete; and "do everything for me" for the pages and Play declarations. Supersedes OD-41's human photo review. The automatic hold on three reporters is **not** part of the owner's decision: it is Claude Code's implementation of "no admin required", open as OD-60 | 2026-12-01 (owner) | ADR-0031 |

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-37 | Age assurance for Meet | A self-declared date of birth, set once and computed server-side in the user's time zone; Play's Restrict Minor Access; a refused minor's devices barred for 365 days; device integrity required; immediate discovery holds on underage reports; Play's Age Signals API when available (S-17). A self-declared date alone may be judged "easily circumvented", which is why the other layers exist | **Resolved 2026-12-03 (owner risk acceptance, no counsel)**: the default ships; see ADR-0033 | Counsel | m1 readiness | Design §8.1; ADR-0026 |
| OD-38 | Store an optional "show me" (orientation-revealing) preference in Nigeria? | **Yes**: optional, consented (`meet_sensitive_data`), stored apart from the profile, applied one way, never displayed, never visible to staff, never in analytics or any aggregate. If counsel says no, `seeking` is dropped and discovery runs on intent and age; the client change is hiding one control | **Resolved 2026-12-03 (owner risk acceptance, no counsel)**: the default ships; see ADR-0033 | Counsel | m1 readiness | Design §8.7; ADR-0026 D5; Same Sex Marriage (Prohibition) Act 2013 `[S]` |
| OD-39 | 18+ surfaces app-only, as an exception to the 2026-10-24 web-parity rule | **App-only.** Discovery, photos, chat, statuses, games and Cowries are Android-app-only; the website keeps meet-ups, the Meet privacy controls and Meet notification settings, through written `PLATFORM` exemptions | **Decided** 2026-11-26 (owner) | Owner | M1-PR11 | ADR-0026 D1 |
| OD-40 | The Meet chat filter fails closed (an exception to OD-21) | **Block before delivery.** Contact details, handles, links and solicitation are never delivered; any error in the screen aborts the send. Errands moderation stays fail-open | **Decided** 2026-11-26 (owner) | Owner | M1-PR4 | ADR-0026 D2; design §8.2 |
| OD-41 | Photo pre-moderation, the `meet_moderator` role and staffing | **Every photo is human-approved** before anyone else sees it. The owner reviews at first and adds `meet_moderator` accounts as Meet grows; Meet stays testers-only until reviews keep up. Two moderators with MFA remain an automatic readiness item before Meet leaves testers | **Decided** 2026-11-26 (owner). **Superseded 2026-12-01** (owner: "I want the photos to be auto approved (no admin required)"): in Nigeria and Rwanda a photo is approved automatically once the media worker has processed it (`meet.photos.auto_approve`, switchable per country), text keeps its human review, and the staffing item is answered by automatic approval instead of two moderators. Photo verification still needs a person | Owner | m1 readiness | ADR-0026 D3, D25; **ADR-0031**; RB-17 |
| OD-42 | The child-safety escalation route (which authority), the CSAE contact and the evidence-retention law | `childsafety@suskiierrand.com` as the published point of contact, plus the reporting route counsel confirms. Until then RB-17 preserves evidence, bans and escalates to the owner the same day | **Resolved 2026-12-03 (owner risk acceptance, no counsel)**: the default ships; see ADR-0033 | Counsel | m1 readiness | Design §8.3, §8.11; RB-17 |
| OD-43 | Ship Meet as a separate Play package before general purchases? | **Recommended: yes**, as `com.suskiierrands.meet`, before `meet.purchases` goes beyond testers, so a Meet strike cannot take errands with it. The module is self-contained and `play_purchases.package_name` already allows it | Proposed | Owner | Before `meet.purchases` general | Design §10.1 risk 1 |
| OD-44 | Cowrie terms | No cash value; forfeited on account deletion (which a balance never blocks); balances may go negative after a refund; refunds go through Google Play; purchase records kept after erasure for accounting, for a period counsel sets `[A]` | Open | Counsel | m2 readiness | ADR-0027; ADR-0028; design §5.4.8 |
| OD-45 | Economy numbers: spend costs, packs, VIP, card thresholds, the XP curve, caps | As design §5.5–§5.15, every number `[A]`. All are `meet.*` remote config, changed with two signatures | Proposed | Owner | M2-PR8 | ADR-0027 |
| OD-46 | Free-Cowrie volume and the welcome grant | A daily cap of 20 free Cowries; a welcome grant of 20 once, after photo approval and 72 hours, counted under the cap | Proposed | Owner | M2-PR9 | Design §5.14 |
| OD-47 | Video calls (the `CAMERA` permission) | **Not built until answered.** Voice ships first; video would need both people photo-verified and a match at least 72 hours old, and adds `CAMERA` in its own PR | Open | Owner + counsel | M3-PR9 | ADR-0026 D11 |
| OD-48 | Text statuses for Members in M1, before VIP exists? | **Yes, text only.** Photo statuses need photo verification and pre-moderation. Posting becomes a Silver (VIP) perk when `meet.vip` is on | Proposed | Owner | M1-PR7 | ADR-0026 D13 |
| OD-49 | An automatic discovery hold on underage and child-safety reports, against OD-25's "nothing automatic" | **Yes**: a reversible visibility hold, not a sanction. Suspensions stay human decisions | Proposed, and **in force as the default** (built in M1-PR4). Not answered by the owner's 2026-12-01 decision, which did not mention it. ADR-0031 adds a threshold hold on top as Claude Code's implementation; that extension is OD-60 | Owner | M1-PR4 | ADR-0026 D16; **ADR-0031** |
| OD-50 | The Meet restricted-terms list and the Pidgin, Yoruba, Igbo and Hausa number words in the contact filter | Seeded as data, every term `[A]`, until counsel signs the terms (as OD-24) and native speakers review the number words. The filter's test vectors mark each such word `[A]`. The same reviewers confirm the Meet first-name rule: since the review of M1-PR3 each letter may carry up to two combining accents after NFC, which covers a tone over ọ or ẹ; whether any Yoruba, Igbo or Hausa spelling needs more is `[A]` | Open | Counsel + native speakers | m1 readiness | Design §8.2; `contracts/v1/fixtures/meet/contact_filter_cases.json` |
| OD-51 | Revenue on the personal payments profile before OD-29 is settled | Decision 4 supersedes OD-29 **for in-app digital goods only**; the financial-features declaration stays "none". Either accept revenue on the personal profile with monthly report downloads (RB-18), or wait for the organisation account | Open | Owner | m2 readiness | ADR-0028; design §10.1 risk 4 |
| OD-52 | Does a block made in Meet also apply to errands? | **Yes.** `is_blocked_pair` is unchanged and applies everywhere; `blocks.source` records where the block was made | Proposed | Owner | M1-PR4 | Design §8.4 |
| OD-53 | A Supabase plan upgrade and working backups before Meet leaves testers (revisits OD-33) | **Required.** Both are readiness items the database enforces before `meet.v5` goes beyond testers and before purchases: photos fill the Free plan's storage at about 600 profiles, and balances and purchase tokens are money-equivalent records | Proposed (enforced by the readiness guard) | Owner | m1 readiness | ADR-0026 D23; design §2.11 |

## Raised by the Rwanda opening (OD-54 … OD-59, 2026-12-01)

The owner asked for Suskii Errands to open to Rwanda on 2026-12-01, after being told the legal
position, and files the NCSA registration in parallel ([ADR-0029](adr/0029-rwanda-opens-on-launch-terms.md)).
Built as migration `20261201120000_rwanda_country_pack`; the pack is `docs/research/country-packs/RW.yaml`.

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-54 | Rwanda's terms and privacy policy | **Answered for now (owner, 2026-12-01): the same published pages as Nigeria**, which closes the pack's legal gaps. Those pages say the service is in Nigeria, amounts are in naira, governing law is Nigerian and the privacy basis is the NDPA. A Rwanda-aware version (Law 058/2021: NCSA, the 48-hour breach notice, storage and transfer basis, the contracting entity) should replace them before RW goes `live`; a new version is a new `legal_documents` row by migration | Open | Owner + counsel | RW `live` | RW.yaml `legal`; research pass 2 |
| OD-55 | NCSA registration, storage outside Rwanda and a DPO (Law 058/2021 Arts 29, 48, 50) | **The owner files the registration in parallel (2026-12-01).** Art. 50 requires storage in Rwanda unless NCSA certifies storage abroad; the database is in London (OD-15). Until the certificate exists, every Rwandan sign-up is stored without it, which the owner accepted knowingly. **2026-12-03**: the owner (Faberon Group Technologies Limited, RC 10021233) filled the Data Controller form and the storage-outside-Rwanda form; still to add the Rwanda representative (Art. 39) and send. NCSA's form says storage and transfer outside Rwanda each need a separate authorisation | Open | Owner + counsel | Before RW opens to the public (beta) | RW.yaml `data_protection` [V] Official Gazette |
| OD-56 | Rwanda's service areas and price guardrails | **All 30 districts**, centred on their seats (approximate [S]; four seats disputed, RW.yaml says which was used), as Nigeria serves its states. Guardrails: Nigeria's placeholders scaled at near naira–franc parity [A], in the dev seed only, as Nigeria's are (OD-23). The testers' sandbox was seeded before Rwanda existed, so RB-08 §Rwanda step 1 inserts the RW rows there by hand; skipped, Rwanda would run with no price caps beside a capped Nigeria | Proposed | Owner | Calibration with pilot data | RW.yaml `launch`, `pricing`; RB-08 §Rwanda |
| OD-57 | People in Rwanda who are already Nigerian accounts, and the release order | The clients fall back to Nigeria for a country the server does not serve, so **Rwanda must be `beta` before the app reaches Rwanda on Play**, or new Rwandans still become Nigerian accounts. Accounts already created cannot be moved: `set_initial_country` refuses a change and nothing else writes `profiles.country_code`. Default: ask them to re-register. Alternative: an audited super-admin RPC that refuses any profile with history | Open | Owner | RW `beta` | ADR-0029 Consequences |
| OD-58 | Suskii Meet in Rwanda | **Meet v5 is held off** by a `meet.v5` row for RW (`enabled = false`), which overrides the global row, until counsel clears Meet for Rwanda (age, content, guidelines, Kinyarwanda moderation). **Today's group meet-ups are not held off**: they have no country gate (the home button always shows, and `create_meetup` checks only that the profile has a country), so Rwandan accounts can create and join meet-ups among Rwandans as soon as RW is `beta`. Default: leave them on, as for Nigeria. Alternative: a per-country `remote_config` key read by `create_meetup` / `join_meetup` and the home button, which is new Meet work | **Decided 2026-12-01** (owner: "Rwanda to access the meet too and all features too"): meet-ups stay on; Meet v5 follows the global rollout in RW like NG (migration `20261201120100`, ADR-0030) | Owner + counsel | RW `beta` (meet-ups); Meet rollout beyond testers (v5) | `private.meet_flag_on`; `20261024120100_suskii_meet`; migration `20261201120000` |
| OD-59 | Rwandan ID types and the police-clearance document | `["national_id", "passport"]` [A]. The national ID is 16 digits and its check digits are secret, so only its shape can be checked; the Single Digital ID replaces it from Oct 2026 – Jun 2027 (format unpublished). Police clearance: the NPPA Criminal Record Certificate or the RIB clearance, both via IremboGov [V]. The app's ID-type pickers are still Nigeria's lists, a frontend item filed in HANDOFF | Proposed | Owner + counsel | Rwandan provider verification | RW.yaml `kyc` |
| OD-60 | The automatic threshold hold that stands in for moderators (ADR-0031) | **3 reporters in good standing within 30 days** (each eligible for 7 days, accounts that shared a handset counted once) hold the person, silently; the hold is **sticky** until a person resolves every report behind it, and follows the handset to a new account. All numbers `[A]`, chosen by Claude Code, in `meet.reports.auto_hold`. Please confirm the three numbers and that a hold should stay until somebody reviews it rather than lapse after a time | Proposed | Owner | Before Meet goes general | ADR-0031 Decision and Consequences |

## Raised by Meet VIP through RevenueCat (OD-61 … OD-63, 2026-12-06)

The owner chose Google Play Billing, Apple IAP and RevenueCat for the Meet VIP subscription on
2026-12-05 ([ADR-0035](adr/0035-meet-vip-revenuecat.md)). Built as migration
`20261206120000_meet_vip_revenuecat` and the `revenuecat-webhook` and `meet-subscription` functions.

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-61 | RevenueCat as a processor in the privacy notice and the DPIA | RevenueCat receives an opaque customer id we mint and the store's purchase metadata; never a name, phone or Supabase id. The privacy notice's processor list and the DPIA need one line each `[A]` on wording | Open | Owner + counsel | Before `meet.vip` leaves testers | ADR-0035 §Consequences |
| OD-62 | The VIP price, plans and perks | **Answered in part 2026-12-08: VIP is $6.99 a week, and every Meet plan renews automatically** (owner, in writing). Premium and Gold keep ADR-0036's figures. Plans and prices are set in Play Console and App Store Connect, not by us; the app shows the store's own price. **Built VIP perks: `priority_visibility`, `vip_badge`, `chat_themes`, `read_receipts`** (`meet.tiers.vip`, `20261206150000`, ADR-0036/ADR-0037). VIP does not lift likes or winks: since `20261206150000` those are Premium 200/100 and Gold 300/150 (OD-65), and a member with VIP alone keeps 50/10 (corrected 2026-12-08; this cell said "200 likes and 100 winks a day", which was true only before `20261206150000`). Sandbox purchases count while `meet.vip.accept_sandbox` is true | Answered in part | Owner | Before `meet.vip` is switched on | ADR-0035 D4, D6; OD-45 |
| OD-63 | Rwanda's withdrawal minimum and approval thresholds | **RWF 1,000 minimum; one approver from RWF 500,000, two from RWF 2,000,000** `[A]`, the Nigerian figures converted and rounded (migration `20261206130000`, PR #158). Before it, the global value meant RWF 100,000 | Proposed | Owner | Before live Rwandan payouts | Phone end-to-end test 2026-12-06 |

## Raised by Meet subscription tiers (OD-64 … OD-65, 2026-12-06)

Premium, Gold and VIP ([ADR-0036](adr/0036-meet-subscription-tiers.md), migration `20261206150000_meet_tiers`).

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-64 | Four tier perks that conflict with Meet safety decisions | **Answered 2026-12-06: "use safer version".** Visitors with browse-privately and no blocked viewers; Active today, not Online; city counts, not pins; read control free, seeing receipts VIP | Answered | Owner | — | ADR-0037, migration `20261206160000` |
| OD-65 | Tier figures not in the brief | **Answered 2026-12-06: "use your recommendation".** Premium 200 likes / 100 winks / 50 chats a day; Gold 300 / 150 / 100 (the ceiling); members 50 / 10 / 20. Event tickets without a fee for Gold stay **unset** until paid events exist | Answered | Owner | — | ADR-0036, ADR-0037 |

## Raised by the service charge and payment methods (OD-66 … OD-67, 2026-12-08)

OD-61 … OD-65 are Meet's, above.

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-66 | Bank transfer and USSD for Rwandan customers | The owner asked for bank transfer in every country and USSD in Rwanda. Flutterwave's Pay With Bank Transfer covers Nigeria, Ghana, Egypt and Kenya only [V, 2026-12-08], and its USSD is for naira [S], so Rwanda offers **mobile money (MTN MoMo, Airtel Money) and card** until a gateway that collects Rwandan bank transfers is chosen. A mobile money payment is approved on the customer's own phone. Which gateway, if any: VERIFY-IN-RESEARCH | Proposed | Owner | Before Rwanda takes payments in the app | ADR-0041; `20261208120200_payment_methods_by_country` |
| OD-67 | The 5% service charge when money goes back | Claude Code's defaults `[A]`: the charge is on the agreed price **before** a promo; a partial refund returns the same share of the charge; a cancellation that is nobody's fault returns all of it; a late cancellation keeps only the charge on the cancellation fee; a chargeback returns everything; goods money and tips carry no charge. Please confirm, or say which differ | Proposed, **in force as the default** | Owner | Before the first refund in production | ADR-0040 Decision 5; `100_service_charge_test` |

**Note to OD-67, 2026-12-17: a carve-out for the owner to confirm.** The owner's launch answers of
2026-12-15 changed OD-67 to "never refund the 5% service charge" (chargebacks are forced by the bank
and go to the lawyer). That answer is not yet written into the row above or built. Audit fix A.4
(`20261215120400_card_retry_after_decline`, branch `fix/audit-open-findings`, not yet merged) adds a
case the rule did not consider: a customer whose card is charged **after** the payment attempt had
already failed or expired, when the job can no longer take the money (a newer attempt is open, the
request was cancelled, the terms changed, or a promo was on the attempt). No service can be given
for that charge, so the server refunds the **whole** amount with refund reason `paid_after_close`.
Because the whole payment is held (ADR-0040 decision 3), that amount includes the service charge,
and the platform also absorbs the gateway's fee (`gateway_fees` leg, money-flows 5d). Claude Code's
reading `[A]`: the "never refund" rule is about a service that was ordered, and keeping a charge
for a payment that funded nothing would be keeping money for nothing. **Owner: please confirm that
`paid_after_close` refunds stay a full refund, carved out of the never-refund rule**, or say the
charge should be kept. Nothing else about OD-67 is decided here.

## Raised by the wave-1 countries (OD-68 … OD-71, 2026-12-09)

| ID | Topic | Answer or default | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-68 | Terms and privacy for Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire | **Answered for now (owner, 2026-12-09): the same published pages as Nigeria and Rwanda**, Meet's guidelines and child-safety page included, which closes the packs' legal gaps. The pages say naira, Nigerian law and the NDPA; each country needs its own law, regulator, breach notice and transfer basis named (as OD-54 for Rwanda) | Open | Owner + counsel | Before any of them goes `live` | ADR-0048; each country's yaml `legal` |
| OD-69 | French for Côte d'Ivoire | French is the official language; the platform is English only (ADR-0032, #140), so Côte d'Ivoire ships in English. Adding French means a locale in both apps, the website, the legal pages, push copy and Ask Suskii's facts and evals, which ADR-0032 removed for Pidgin. Default: **English until the owner decides** | Open | Owner | Before CI marketing | CI.yaml `languages` |
| OD-70 | Data-protection registrations per country | **The owner files in parallel and accepted the risk in writing (2026-12-09)**: Ghana's Data Protection Commission (Act 843, registration before processing); Kenya's ODPC (DPA 2019, above the turnover/staff thresholds); Uganda's PDPO (annual, applies to offshore entities); South Africa's Information Regulator (Information Officer registration, prior authorisation for criminal-behaviour information) plus PASA TPPP for holding funds (OD-12); Côte d'Ivoire's **ARTCI** under **Law 2013-450** (prior declaration; prior authorisation for biometrics and transfers abroad, and silence is refusal). The database is in London (OD-15) | Open | Owner + counsel | Before each country goes `live`; ARTCI before any Ivorian KYC selfie if counsel says so | ADR-0048; R-36; each yaml `data_protection` |
| OD-71 | What Flutterwave's documentation does not settle for these countries | Settle each in test mode before the country goes `live`: (a) Ghana's mobile money checkout value (`mobilemoneyghana` or `ghanamobilemoney`) and network names; (b) Côte d'Ivoire's (`mobilemoneyxof`); (c) South Africa's `account`/`1voucher` enablement; (d) mobile money payout codes for Ghana, Uganda and Côte d'Ivoire (`GET /v3/banks/{country}?include_provider_type=1`); (e) the payments worker's per-country transfer fields: `destination_branch_code` for GH and UG banks, `meta` email/address/mobile and names for ZA, `meta` sender details for KE M-Pesa; (f) whether Flutterwave enables KES bank transfers. Until then: card only in GH, ZA and CI; mobile money payouts in Kenya only | Open | Claude Code (with a test-mode key) | Before each country goes `live` | ADR-0048; developer.flutterwave.com read 2026-12-09 |

## Raised by the removal of direct payment (OD-72, 2026-12-15)

With direct payment gone ([ADR-0051](adr/0051-in-app-payment-only.md)), every shopping errand settles
its goods through the item float (OD-04). Making that work end to end left three questions about the goods money that only the
owner can answer. Each has a default in force today.

| ID | Topic | Default we are building | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-72 | The goods money after the job | (a) **Where the provider's reimbursement goes.** The goods reimbursement (`item_float_released_minor`) is credited to the provider's wallet and **stays there until they withdraw it**, because `private.pay_out_settled_jobs` pays out only the job's net share. Should it be paid out automatically with the job, or does a withdrawal remain the way? (b) **A receipt the customer disputes.** In a dispute, the goods money is settled on the provider's receipt and the officer decides only the job's price. The officer cannot correct a receipt amount they believe is false. Should `resolve_dispute` take a goods amount? (c) **A receipt that never comes.** A float job confirmed before `20261215130000` with no receipt stays unsettled until its provider files a first receipt. `recognise_earnings` refuses it every hour (`ERR_ITEM_FLOAT_PENDING`), and the auto-approval sweep needs a receipt. Nothing forces the provider to file, and support finds these jobs by query (RB-08 *Cut-over*). After a deadline, should the float be refunded to the customer as "nothing bought"? Defaults `[A]`: (a) the wallet, (b) the receipt stands, (c) support chases the provider, with no automatic refund | Open | Owner | Before the in-app cut-over of the live backend | ADR-0051 D4; `…20261215130000_remove_direct_payment` (`resolve_dispute`, `submit_float_receipt`); `…20261205120000_flutterwave_payments` (`pay_out_settled_jobs`) |

## Raised by the security pass (OD-73, 2026-12-18)

| ID | Topic | Default we are building | Status | Owner | Needed by | Evidence |
|---|---|---|---|---|---|---|
| OD-73 | How long payment webhook events are kept | Stored events are now minimised (ADR-0053), and a daily job can drop whole months of them once `webhook_events.retention_months` is set in remote config. **Default `[A]`: no period, so nothing is dropped.** Counsel to say whether they are payment records, kept as long as financial records must be (several years; the period for Nigeria and Rwanda is `VERIFY-IN-RESEARCH`), or only a delivery log behind the ledger (about thirteen months would cover a chargeback window and a year of reconciliation `[A]`). The ledger, the payments table and the gateway's references are kept regardless | Open | Counsel | Before the oldest stored events are a year old (December 2027) | ADR-0053; `…20261218160200_webhook_storage_minimised` (`drop_expired_webhook_partitions`) |

## Resolved

Answered by the client in session on 2026-10-12, each by choosing between the built default and
its alternatives. Every one chose the default, so no configuration changed: these rows record
that the default is now the decision, not an assumption. One default was only half built and was
finished the same day (OD-04's top-up); OD-13's still waits on the identity vendor.

| ID | Answer | Date | Implemented by |
|---|---|---|---|
| OD-01 | The platform funds the referral commission from its 12.5%; provider earnings are untouched | 2026-10-12 | Money-flows 1c `platform_referral_expense`; `…20260922120100_referrals`; `35_referrals_test` |
| OD-02 | Lifetime of the referred account, with no cap until an admin sets one per country or campaign | 2026-10-12 | `referral.duration_months` and `referral.max_earned_minor` (both 0 = no cap), `…20260922120100_referrals` |
| OD-03 | Both referrers earn 2.5% of net, at most 5% per job, platform-funded | 2026-10-12 | `referral.max_referrers_per_job` = 2, `…20260922120100_referrals` |
| OD-04 | A receipt above the float is never charged automatically; the provider asks for a top-up the customer approves in the app, otherwise the difference goes to a dispute | 2026-10-12 | `…20261012120000_float_top_ups` (built the same day): `request_float_top_up` and `respond_float_top_up`, one per job, at most the float again, its own payment; declined, unanswered or unpaid reimburses the whole float and leaves the rest to a dispute. Money-flows 3d; `51_float_top_ups_test` |
| OD-05 | No insurer at launch: the customer declares value and claims run through disputes | 2026-10-12 | `requests.declared_value_minor`; disputes, `…20260921121400_disputes` |
| OD-06 | 12.5% commission in every country | 2026-10-12 | Country config, snapshotted per job in `jobs.commission_rate_bps` (`…20260921121000_payments`); NG pack `verified`. **Superseded by the 2026-12-05 row below** |
| OD-06 | **10% commission** in every country (owner, 2026-12-05) | 2026-12-05 | ADR-0034; `remote_config.commission_rate_bps` = 1000, `…20261205120000_flutterwave_payments`; `98_flutterwave_payments_test` |
| OD-10 | **The platform pays every gateway fee**: the provider gets exactly 90% and receives every payout in full (owner: "Suskii absorbs it", 2026-12-05) | 2026-12-05 | ADR-0034; `remote_config.gateway_fee_bearer` = `platform`, `jobs.gateway_fee_bearer` snapshotted at capture; posting 1d with the fee on top |
| OD-07 | Nigeria only on launch day; the others follow as their packs are verified and counsel signs off | 2026-10-12 | ADR-0001 (now Accepted); `private.country_pack_gaps` enforces the go-live rule |
| OD-08 | The gateway fee on a refund is split by fault: the platform absorbs it when nobody is at fault, and it is deducted for a late customer cancellation | 2026-10-12 | `cancel_job` and `cancellation_fee_bps`, `…20260921121100_refunds_and_cancellations` |
| OD-11 | Flutterwave primary, Paystack secondary; Stripe only where a Suskii entity exists in the US, UK, EEA, CA or CH | 2026-10-12 | ADR-0004; `payments-worker` routing per country pack. The adapters still wait on merchant accounts (action 4, S-12) |
| OD-13 | On-device liveness daily; the vendor 1:1 selfie check weekly and on risk triggers | 2026-10-12 | **Not built.** It joins `set_online` with the identity vendor (ADR-0005, action 7) |
| OD-19 | The cancellation fee goes to the provider, net of commission | 2026-10-12 | Money-flows 5a; `…20260921121100_refunds_and_cancellations` |
| OD-25 | Nothing automatic: suspension and payout holds stay explicit, audited human decisions | 2026-10-12 | `…20260921120300_risk` raises flags only; `suspend_provider` and `suspend_organization` require a person and an end date |

Still owed: **OD-24** (counsel signs the restricted list), **OD-12** (counsel on funds holding),
the Meet v5 counsel rows **OD-37, OD-38, OD-42, OD-44 and OD-50**, and the remaining proposed rows,
where silence means the default is built.
