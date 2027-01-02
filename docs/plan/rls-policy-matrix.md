# RLS policy matrix

| | |
|---|---|
| Owner | Claude Code |
| Date | 2026-09-16 |
| Status | Phase 1 draft — every cell becomes a pgTAP allow **and** deny test in Phase 2 |
| Evidence | Spike [S-13](../research/spikes/S-13-results.md) (17/17 on plain Postgres); spec `security.supabase_specific` |
| Companion | [erd.md](erd.md) |

## Why this matrix has a "writable columns" dimension

S-13's headline finding: **RLS does not protect a column.** A policy decides *which rows* a user may update; it cannot stop the user rewriting `status`, `trust_level` or `agreed_amount_minor` on a row they legitimately own. Column-level `GRANT UPDATE (col, …)` does that work. A matrix that lists only policies would design this hole straight back in, so every writable table below names its writable columns explicitly. Everything not named is read-only to clients.

## Roles and how they are established

| Role | Database role | Established by | Re-checked by |
|---|---|---|---|
| Anonymous | `anon` | No JWT | — |
| User (customer and/or provider) | `authenticated` | Supabase JWT; `sub` = user id | `auth.uid()` |
| Provider (acting) | `authenticated` | Same JWT; **not a separate DB role** — mode is a UI concern, eligibility is data | `private.is_active_provider()` reads `provider_profiles` + verification |
| Job participant | `authenticated` | Relationship: customer of the request, or assigned provider/worker | `private.is_participant(request_id)` |
| Business owner / dispatcher | `authenticated` | Row in `organization_members` | `private.org_role(org_id)` |
| Admin roles (6) | `authenticated` | Custom Access Token Hook adds `admin_roles` claim | `private.has_admin_role(role)` **re-reads `admin_users` and requires `aal2`** (MFA) — the claim alone is never trusted for sensitive data (spec) |
| (rev. 2026-11-26) Meet moderator | `authenticated` | `admin_role` `meet_moderator` (Meet v5 D25, OD-41), granted through the four-eyes staff change | Meet trust and safety only, through `admin_meet_*` functions in country scope. Like every other role, it has a column only in the sections where it has access: §1 below, and the Meet v5 rows as they land. Everywhere else it has none. `is_any_admin()` admits it, so since `20261126120000` that helper gates nothing |
| Backend | `service_role` | Edge Functions and Cloud Run only | `BYPASSRLS` — but still needs table grants (S-13 finding 3). Never in any client |

### Helper functions

All `STABLE`, `SECURITY DEFINER`, `SET search_path = ''`, `EXECUTE` granted to `authenticated` only.

| Function | Returns | Note |
|---|---|---|
| `auth.uid()` | `uuid` or NULL | Must `nullif` the claims GUC **before** the JSON cast, or unauthenticated calls raise `22P02` instead of returning NULL (S-13 finding 2) |
| `private.is_participant(request_id)` | boolean | Customer of the request, or `jobs.provider_id`/`worker_id` |
| `private.is_active_provider()` | boolean | Provider verified, not suspended, documents valid |
| `private.org_role(org_id)` | `business_role` or NULL | |
| `private.has_admin_role(role)` | boolean | DB re-check + `auth.jwt() ->> 'aal' = 'aal2'` |

Policies call these rather than inlining joins, so a rule changes in one place and pgTAP tests the function once.

## Legend

| Cell | Meaning |
|---|---|
| `—` | No access. Default deny: no policy exists |
| `R` | Read all rows |
| `R:own` | Read rows where the user is the subject/owner |
| `R:part` | Read rows of jobs the user participates in |
| `R:org` | Read rows belonging to the user's organisation (owner/dispatcher) |
| `R:scope` | Read rows within the admin's country/assignment scope |
| `I:own` | Insert rows owned by the user (`WITH CHECK` on ownership) |
| `U:own(cols)` | Update own rows, **only the listed columns** (column grant) |
| `F` | No direct write; via a named `SECURITY DEFINER` function only |

Every table below has `ENABLE ROW LEVEL SECURITY` **and** `FORCE ROW LEVEL SECURITY` (S-13 finding 5).

---

## 1. Reference and configuration

| Table | anon | User | Support | Verification | Finance | Dispute | Meet moderator | Super admin |
|---|---|---|---|---|---|---|---|---|
| `currencies` | R | R | R | R | R | R | R | R + F |
| `countries` | — | — | R | R | R | R | — | R + F (four-eyes) |
| `cities`, `zones` | R | R | R | R | R | R | R | R + F |
| `service_categories` | R | R | R | R | R | R | R | R + F (`admin_save_service()`, `admin_set_service_active()`; no delete) |
| (rev. 2026-11-03) `service_categories` rows are readable when inactive, so a past request keeps its service's name; pickers filter `active`. Support and verification read the admin list through `admin_service_catalogue()` | | | | | | | | |
| per-country category settings: `countries.config` and the country pack, not a table (rev. 2026-10-13) | — | R | R | R | R | R | R (as a user, via `get_bootstrap()`) | R + F (four-eyes, via `propose_config_change()`) |
| `feature_flags` | — | — | R | R | R | R | — | R + F (four-eyes) |
| `remote_config` (rev. 2026-11-26: the row was missing) | — | — (client-visible keys via `get_bootstrap()`) | R | R | R | R | — | R + F (four-eyes, via `propose_config_change()`) |
| `config_changes` (rev. 2026-11-26: the row was missing) | — | — | R | R | R | R | — | R + F (`propose_config_change()`, `review_config_change()`) |
| `legal_documents` | R | R | R | R | R | R | R | R + F |
| `prohibited_items` | — | R (active rules; not `match_terms`, 2026-12-18) | R (not `match_terms`) | — | — | R | — | R + F |
| `price_bands` | — | — | R | — | — | R | — | R + F |

Clients get country configuration through `get_bootstrap()`, which returns the **client-safe subset** — not by selecting `countries`, whose `config` holds vendor routing and thresholds (draft review 1.7).

(rev. 2026-11-26, `20261126120000_meet_v5_enum_values`) The Meet moderator column is `—` on every read in this section that only staff have. `countries`, `feature_flags`, `remote_config` and `config_changes`, and the functions `config_change_queue()`, `country_pack_readiness()`, `admin_overview()`, `kpi_jobs_by_state()`, `kpi_funnel()` and `kpi_supply_demand()`, all admitted "any admin" through `is_any_admin()` or an `enum_range` over `admin_role`, which grows with the enum. They now name the five roles they admitted before, so nothing changed for those roles. Meet moderation is its own world (D25) in both directions: errands staff do not read Meet, and a Meet moderator does not read errands configuration, staff grants, promo budgets or operations. The one any-admin check left open is the role-name validation in a staff change, because that is how the role is granted.

(rev. 2026-12-22, `20261222120510`) `admin_overview()` also counts what waits for staff, by country and inside the caller's scope. Each count is for the roles that can work that queue and NULL for everybody else: `tickets_waiting` and `reports_waiting` for support, `kyc_waiting` (ID steps and businesses) for verification officers, `withdrawals_waiting` and `payouts_by_hand_waiting` (with the finished jobs that wait for an account to be checked) for finance, `exports_waiting` for a super admin alone, `meet_reports_waiting` for a Meet moderator who also holds one of the five roles. A country admin counts as support and as a verification officer; a super admin gets them all. Nobody is counted their own ID step or a report about themselves. `get_queue_alarm()` gives the platform's totals and ages, with nobody named, to `service_role` only.

(rev. 2026-12-30, `20261230200000`) Two more of these for whoever decides Meet selfies: `meet_selfies_waiting`, and `meet_selfies_oldest_hours` for the oldest of them. They are for a verification officer, and for a Meet moderator who also holds one of the five roles, by the country of the Meet profile. A country admin gets them as a verification officer does; the console keeps the card, like the page, from them.

## 2. Identity and relationships

| Table | anon | User | Participant | Support | Verification | Finance | Dispute | Super admin |
|---|---|---|---|---|---|---|---|---|
| `profiles` | — | R:own, **U:own(`display_name`, `language`, `avatar_path`)** | R (public card fields via `get_provider_card()` only) | R:scope | R:scope | R:scope | R:scope | R |
| `user_devices` | — | R:own, F (`register_device`; rev. 2026-12-31, `20261230130500`: an alert address belongs to the last registration that names it, so registering takes it off every other row, somebody else's included) | — | R:scope | — | — | — | R |
| `consents` | — | R:own, F (`record_consent`) — append-only | — | R:scope | R:scope | — | — | R |
| `blocks` | — | R:own, I:own, delete own (errands blocks; rev. 2026-11-27, a Meet block is made, listed and lifted through `meet_block()`, `meet_blocked_profiles()`, `meet_unblock()` and never read from the table, whose `blocked_id` would be the auth uid behind a Meet profile) | — | R:scope (errands blocks only) | — | — | — | R |
| `favorites` | — | R:own, I:own, delete own | — | — | — | — | — | R |
| `trusted_contacts` | — | R:own (the number as `phone_masked`; the ciphertext opens for nobody but the export), I:own via F (`add_trusted_contact`, which seals the number; max 5 by trigger), **U:own(`name`)**, delete own | — | — | — | — | — | — |
| `private.contact_phones` (rev. 2026-12-22, OD-79) | — | F only: `set_contact_phone()` seals the number the person types, `my_contact_phone()` reads it back masked; no grant on the table | — | the full number through `sos_contact_phone()`, while an alert they may read is open, and `staff_job_contact()`, for a paid job in their countries that has stopped moving or is under a chargeback review, never one they are on; both audited first; an account found by its exact number through `admin_user_search()` | an account found by its exact number through `admin_user_search()` | — | — | as support; masked in `admin_onboardings_list()`, which country admins read too |
| `saved_places` | — | R:own, I:own via F (`add_saved_place`), **U:own(`label`, `point`, `landmark_note`)**, delete own via F (`remove_saved_place`); the one home place via F (`set_home_place`, read as coordinates through `my_home_place`; `is_home` readable, never client-writable, 20261202130000); access note via F only (`set_saved_place_access_note`, `get_saved_place_access_note`), sealed at rest (ADR-0018) | access note via `reveal_access_note(request_id)` for the assigned provider **during an active job only** (`en_route`, `arrived`, `in_progress`; each read is a `job_events` row the customer sees). The customer sets a request's note with `set_request_access_note()`; it is deleted when the job leaves that window | — | — | — | — | — |
| `notification_preferences` | — | R:own, I:own, **U:own (every column; `user_id` stays the caller's, before and after)** (rev. 2026-12-22, `20261222150000`: a switch is saved with `INSERT … ON CONFLICT DO UPDATE`, which PostgREST writes over every column it sends, the key included, so without the three key columns no switch was ever saved; rev. 2026-11-30, `20261126120400`: `category` may also be `social` or `social_nudges`, the Meet categories `private.notification_category()` maps each kind to) | — | R:scope | — | — | — | R |
| `account_deletion_requests` | — | R:own, F (`request_account_deletion`, `cancel_account_deletion`) | — | R:scope | — | — | — | R |
| `data_export_requests` | — | R:own, F (`request_data_export`) | — | R:scope | — | — | — | R |
| `admin_users` | — | — | — | — | — | — | — | R + F (four-eyes) |

`profiles.customer_verification`, `provider_verification`, `trust_level` and `active_mode` have **no client grant**. `active_mode` changes through `set_active_mode()`. `contact_phone_set_at` (rev. 2026-12-21) has none either: it changes through `set_contact_phone()`, and erasure clears it. Nor has `country_code` (rev. 2026-12-31): `set_first_country()` or `set_initial_country()` sets it once, `change_my_country()` changes it. Super admin deliberately has no read on `trusted_contacts` and `saved_places`: nobody operates on them, so nobody sees them.

## 3. Providers, businesses and fleets

| Table | anon | User | Participant | Org owner / dispatcher | Support | Verification | Super admin |
|---|---|---|---|---|---|---|---|
| `provider_profiles` | — | R:own, **U:own(`bio`, `vehicle_type`, `business_name`)**; `online` via F (`set_online` — selfie check, documents, busy-as-customer) | public card via F | R:org | R:scope | R:scope | R |
| `provider_services`, `provider_service_areas` | — | R:own, F (`update_services`) | — | R:org | R:scope | R:scope | R |
| `provider_live_location` | — | F only (`heartbeat`, movement-gated) | position of **own assigned provider** during active job via Broadcast, not select; the last one of the job's trail via F (`job_live_position()`) | fleet map via F (`org_fleet_positions`) | — | — | — |
| `availability_schedules` | — | R:own, I:own, **U:own(`weekday`, `start_time`, `end_time`)**, delete own | — | R:org | — | — | R |
| `organizations` | — | R (members; registration number and tax id as `registration_masked` and `tax_id_masked` only, 2026-12-18) | public name via card | R:org, **U:org-owner(`legal_name`)** before verification only | R:scope | R:scope | R |
| `organization_members` | — | R:own | — | R:org, F (`invite_member`, `set_member_role`) | R:scope | R:scope | R |
| `private.org_email_invitations` (rev. 2026-12-22, `20261222130500`) | — | F only: `my_organization_invitations()` lists what waits for the caller's own **confirmed** address, `accept_organization_invite()` turns one into a membership; no grant on the table | — | F, the owner alone invites and withdraws: `invite_member_by_email()`, `remove_member()`; `my_organization_members()` lists each under an opaque id with the address masked. Nothing here differs between an address with an account and one without, before or after the person looks | — | — | — |
| `vehicles` | — | R:own (the plate as `plate_masked` only, 2026-12-18), F (`register_vehicle`; an assigned worker must be a worker of the same business) | vehicle type/colour via job snapshot | R:org, F | R:scope | R:scope | R |
| `request_business_details` (rev. 2026-12-31, ADR-0074: a personal errand has a row too when its customer names somebody at the place; it holds that name and number and no org) | — | R:own (the request's customer), F (`set_request_business_details`, draft only) | R:part (assigned provider, after funding) | R:org | R:scope | — | R |
| `admin_onboardings` | — | — | — | — | — | — | R; a country admin reads only their own countries' rows, F (`admin_onboardings_list`) |

Business accounts (20261210170100): `organizations` gains company details and `is_customer` / `is_provider`; registration goes through F (`register_business`), and a business bids only once verified (BU-01, enforced on `offer_threads`). `requests.organization_id` names the business a request is for, and owners and dispatchers read their business's requests. **Country admin** (`country_admin`, always with a `country_scope`) holds the Support and Verification columns inside their countries and onboards people and businesses (F `admin_onboarding_authorise` + the `admin-onboard` Edge Function).

No human reads `provider_live_location` directly — not even super admin. Live position is personal location data (DPIA); ops sees it only through the SOS console for an open incident.

## 4. Verification and KYC — schema `kyc`, not exposed

No role has table privileges on `kyc.*`. The matrix is expressed as **functions**.

| Function | User | Verification Officer | Support | Super admin |
|---|---|---|---|---|
| `start_verification_session(kind)` / `submit_kyc_step(kind, input)` | own | — | — | — |
| `submit_identity(kind, number, photo, issuing country)`, the number and the photo of an ID in one call, with the legal name and the birth date while `kyc.id_details` is on; the country counts for a passport and a driver's licence, and a photo on file counts for the kind of ID it was sent with (rev. 2026-12-30); `submit_identity_document(kind, number)` for the number alone, which installed apps still call. Ten accepted a day, both together | own | — | — | — |
| `get_my_kyc_profile()` → outcomes + reason keys, and which kind of ID is on file (rev. 2026-12-30), never its number | own | — | — | — |
| payout name check: not a client function (rev. 2026-10-13). `add_payout_account()` takes the account; the gateway's name enquiry runs in `payments-worker` and returns through `gateway_record_account_verification()` | own | — | — | — |
| `kyc_review_queue()` (the ID number's row carries the same person's ID photo, whatever was decided about the photo; rev. 2026-12-22), `business_verification_queue()` (one queue per surface, rev. 2026-10-13) | — | scope | — | — |
| `decide_kyc_step(step_id, decision, reason_key)` | — | scope; **writes `audit.log`** | — | — |
| `reopen_kyc_step(step_id, reason_key, reviewed_at)` takes back the approval that was given at that time, and no later one (rev. 2026-12-30); while its provider is suspended, that of an ID number only by a super admin (rev. 2027-01-01) | — | scope, never their own and never of an account they onboarded; **writes `audit.log`**; TOTP code within 5 min | — | as Verification, every country; also the number of somebody suspended |
| `kyc_decided_steps()`: who was approved or refused in the last 90 days, by whom and why; no number and no file (rev. 2026-12-30). An approval of somebody suspended stays until 90 days after the suspension, however old it is (rev. 2027-01-01) | — | scope, never their own | — | as Verification, every country |
| `get_kyc_step_payload(step_id, reason_code)`: what was typed for a step. Either step of an ID answers with all of it: kind, number, issuing country, name, birth date, how each half stands, and whether the number is on another account under another country, without saying whose (rev. 2026-12-30) | — | scope, never their own; **writes `audit.kyc_access` and `audit.log`**, one line for the number and one for the name with the birth date; TOTP code within 5 min | — | as Verification, every country |
| `request_document_access(upload_ref, reason_code)`, then the `kyc-document-url` Edge Function signs → URL valid 60 s | — | scope; **writes `audit.kyc_access`**; TOTP code within 5 min | — | — |
| `verification_summary(user_id)` — status only, no documents | — | scope | scope | yes |

**Deny cases that must have tests:** a user reading their own uploaded document (upload-only bucket — denied, spec); support viewing any document; a Verification Officer deciding their *own* KYC, or taking back their own approval; a signed URL used after expiry.

## 5. Marketplace

| Table | anon | Customer (own request) | Provider | Participant | Support | Dispute | Super admin |
|---|---|---|---|---|---|---|---|
| `requests` | — | R:own; I:own **as `draft` only**; **U:own(`description`, `pickup_*`, `destination_*`, `scheduled_at`, `preferred_price_minor`, `urgency`) `WITH CHECK (status = 'draft')`**; everything else F | open requests matched to them via F (`provider_feed`, PostGIS) — never a table select, so a provider cannot enumerate all requests | R:part | R:scope | R:scope | R |
| `request_media` | — | R:own, F (`attach_media`) | via feed card | R:part | R:scope | R:scope | R |
| `offer_threads` | — | R:own-request | R:own-thread | — | R:scope | R:scope | R |
| `offers` | — | R:own-request (all threads); F (`accept_offer`, `decline_offer`, `counter_offer`) | **R:own-thread only**; F (`create_offer`, `counter_offer`, `withdraw_offer`) | — | R:scope | R:scope | R |
| `jobs` | — | R:part | R:part | R:part — **except `pickup_pin_hash`/`delivery_pin_hash`, which no role selects** | R:scope | R:scope | R |
| `proofs` | — | R:part | F (`submit_proof`) | R:part (display path only) | R:scope | R:scope | R |
| `ratings` | — | R:own-given, and published ratings about them; a provider's published reviews via F (`provider_reviews`: stars, tags, comment, date, no ids); F (`rate_job`, `my_rating`) (2026-12-18) | R:own-given, and published ratings about them; F | R:own-given | R:scope | R:scope | R |
| `reports` (rev. 2026-12-22, `20261222130100`) | — | I:own via F (`report_user()`, `report_meetup()`); R:own for an errand report, without the staff's note, who took or decided it or its case; a meet-up report is never read back (it holds the host's account id) | same | — | R:scope for an errand report; both kinds through F (`user_report_queue()`, `resolve_user_report()`), in scope, never one about themselves, and never deciding their own or an escalated one. Closing one needs a TOTP code within 5 min; taking it does not | R:scope for an errand report, never one about themselves; a meet-up report never | R for an errand report + F (as support, and an escalated one is theirs to close) |
| `moderation_cases` of errand and meet-up content (rev. 2026-12-22) | — | R:own (their own message, request, rating or profile); a case about their meet-up never | same | — | R:scope + F (`moderation_queue()`, `moderation_case_detail()`, `decide_moderation_case()`), never about their own meet-up, and never deciding their own content, a case their own report is on, one with an escalated report on it, or one while a report about a child on it waits to be taken. Every decision needs a TOTP code within 5 min | — | R + F (as support, escalated ones too) |
| `meetups`, `meetup_attendees` (rev. 2026-12-22, `20261222130200`) | — | F only (`list_meetups()`, `get_meetup()`, `my_meetups()`): in the caller's own country, never across a block; first names of who is going (`meetup_attendees()`) for the host and the people going. One staff took down is read by the people going alone, as cancelled, without its description or its host's name. While its host is on hold, or turned away by Meet, it is shown to the host and the people going alone. Somebody Meet turned away still opens what they hosted, and reads nobody's name | same | — | F: the text of a case or report (`moderation_case_detail()`), in scope | — | F (as support) |

**What an offer was for (2026-12-22, `20261222150000`).** A provider reads their own offer threads, and the
errand behind one is closed to them once it leaves the feed, so their list could only show an amount.
F (`my_offer_requests()`) answers for the caller's own threads with what the feed card had said: the
category, the description, how urgent, the place rounded to about a kilometre and the goods money.
Never an address, a landmark note, a photo or the customer; nothing after a block either way; and no
description once staff have taken it down. Once the errand has left the feed, only the provider who was
chosen goes on reading it. To the others it is the category and `closed`: not where it stands, nor for
whom.

The competitive invariant: **a provider never reads another provider's offer amount.** Enforced at two layers — `offers` RLS limits providers to their own thread, and the realtime channel carrying offers is per-provider private (§9). Neither relies on the client choosing not to render.

**`request_media`, Provider "via feed card" (2026-12-17, audit 2026-12-14 B.6, `20261215120100`).**
One helper, `private.feed_card_visible`, holds the feed card's rule (everything `provider_feed` asks
except distance) and decides both halves: a provider fetches the **photos** exactly while the card is
theirs, and reads the **rows** only while they also have a bid on the request. Both end while the
customer has picked another provider and once the request closes, and come back after a release.
Participants, super admin and ticket- or case-scoped staff are unchanged. Branch
`fix/audit-open-findings`, not yet merged.

**A report and its case (2026-12-22, `20261222130100`).** Reporting a meet-up opens the meet-up's
`moderation_cases` row or joins the open one, and `reports.case_id` links them. They are one piece
of work: resolving the report decides the case, deciding the case closes every report on it, and
`moderation_queue()` leaves out a case whose report is still open, because `user_report_queue()`
shows it. `user_report_queue()` and `moderation_case_detail()` hand back private words, so each
writes an audit row before it answers, and nobody reads a meet-up report from the table. The person
reported learns nothing: not the report, not the case, not a dismissal, not a hold. If staff take the
meet-up down its host is told that it came down, as for any content, and not that somebody reported
it. A reason of `underage` or `child_safety` fails the safety alarm at once (RB-17 section 1). Such a
report is taken by itself, never along with another: a decision on its case is refused until every
one on it has been taken, and then closes them all. Upheld, it opens a report about the host in
Meet's own queue (`meet_reports`, subject `meetup`), which a meet moderator or super admin decides,
because support cannot suspend anybody on Meet. Each later one upheld on that meet-up opens its own,
and the host stays on hold until every one is decided.

## 6. Money

`ledger.*` has no client or staff table access. `public` money tables are read-only to clients.

| Table / function | User | Participant | Support | Finance | Dispute | Super admin |
|---|---|---|---|---|---|---|
| `payments` | R:own (the payer) | — (rev. 2026-12-07, ADR-0040: the row carries the customer's service charge, which the provider never sees; the provider's figures come from `get_job_earnings`) | R:scope | R + F (`reconcile`) | R:scope | R |
| `refunds` | R:own (the payer) | — (rev. 2026-12-07, ADR-0040: a refund's amount includes the service charge it returns; `cancel_job` and the dispute notification tell the provider in the job's own terms) | R:scope | R + F (`approve_refund`) | R + F (`resolve_dispute` creates) | R |
| `gateway_defer_outbox()`, which puts off an event nothing was sent for, without using up one of its tries (rev. 2026-12-22) | — | — | — | — | — | — (`service_role` only: the `payments-worker`; sending a refused refund again is the database owner's, RB-02, and so is taking away a payout that waits for the balance, RB-04) |
| `payouts` | R:own (beneficiary) | — | R:scope | R + F (`approve_payout`, four-eyes above threshold) | — | R |
| payouts the gateway has not answered or has refused for the platform's own reason: `staff_stuck_payouts()`, `staff_check_stuck_payout()`, `staff_release_payout()` (rev. 2026-12-22; the holds are in `private.payout_holds`, so the person paid sees only that the payout is delayed) | — | — | — | scope, never one's own | — | yes, never one's own |
| paying by hand (ADR-0066, 2026-12-22): `staff_manual_payouts()`, `staff_manual_payout_totals()`, `staff_take_manual_payout()`, `staff_record_manual_payout()`. The two that act need a fresh code; taking a payout returns its account number, audited each time. Who did what, and the notes, are in `private.manual_payout_steps`, which no client role reads | — | — | — | scope; never pays one's own | — | yes; never pays one's own |
| checking an account by hand (ADR-0066, 2026-12-22): `staff_unchecked_payout_accounts()`, `staff_open_payout_account()`, `staff_confirm_payout_account()`, only for a country where payouts are made by hand. The list says how much waits for the person, never the number. The number and the name seen are audited and kept in `private.payout_account_checks` | — | — | — | scope, never one's own | — | yes, never one's own |
| `withdrawals` | R:own, F (`request_withdrawal` — KYC, name match, min balance, biometric/PIN confirm on device, integrity token) | — | R:scope | R + F (approve) | — | R |
| `tips` | R:own, F (`add_tip`) | R:part | R:scope | R | R:scope | R |
| `float_top_ups` | F (`request_float_top_up` by the provider, `respond_float_top_up` by the customer; OD-04, one per job) | R:part | R:scope | R:scope | R:scope | R |
| `promo_codes` | via F (`validate_promo`); no table read (2026-12-18) | — | R via F (`admin_promo_codes`) | R via F (`admin_promo_codes`) | — | R + F (four-eyes) |
| `promo_redemptions` | R:own | — | R:scope | R | — | R |
| `webhook_events` | — | — | — | R | — | R |
| `my_balances()`, `available_balance()`, `my_wallet_transactions()` → balances, what is spendable, history with why a withdrawal was refused and the job payouts that failed (rev. 2026-12-22) | own | — | scope | scope | — | yes |
| price breakdown, customer side: `get_payment_quote(request, promo)` before paying (rev. 2026-12-31, `20261230130000`: refused, like `start_payment()`, while the provider may not take work, and the customer is not told why), then the `payments` row's own columns (`job_amount_minor`, `service_charge_minor`, `float_minor`, `discount_minor`), never the commission (rev. 2026-12-07, ADR-0040) | own (the customer) | — | scope | scope | scope | yes |
| price breakdown, provider side: `get_job_earnings(request_ids)` (price, commission, net), never the service charge (rev. 2026-12-07, ADR-0040; Support `scope` 2026-12-08, as the function admits it and as `jobs` already gives Support the same columns) | — | provider or assigned worker only | scope | scope | scope | yes |

**Four-eyes** (spec): `approvals.approved_by <> requested_by` is a table `CHECK`, so it holds even if a function has a bug. Applies to payouts and withdrawals above the country threshold, commission changes, country-pack changes, promo budgets and admin role grants.

## 7. Referrals

| Table / function | User | Finance | Support | Super admin |
|---|---|---|---|---|
| `referral_codes` | R:own, F (`get_or_create_referral_code`) | R | R:scope | R |
| `referrals` | R:own-as-referrer (referee **display name only**, never contact details); the referee reads their own row; a blocked referral is read by neither (2026-12-18) | R | R:scope | R |
| `referral_commissions` | R:own | R + F (`release`, `reverse`) | R:scope | R |
| `referral_campaigns` | via F (active campaign for my country) | R | R | R + F (four-eyes) |
| `fraud_flags` | — | R + F (review) | R:scope | R |
| `claim_referral_code(code)` | own, **before first job only** (spec) | — | — | — |

## 8. Communication

| Table | User | Participant | Support | Dispute | Super admin |
|---|---|---|---|---|---|
| `conversations` | — | R:part | R:scope (ticket-linked only) | R:scope (dispute-linked) | R |
| `messages` | — | R:part; F (`send_message` — moderation first, then insert) | R:scope (ticket-linked only) | R:scope (evidence) | R |
| `message_reads` | — | R:part, **U:own(`last_read_message_id`, `read_at`)** | — | — | — |
| `calls` | — | R:part (metadata); F (`start_call` → LiveKit token, participants only, job window only) | R:scope | R:scope (evidence) | R |
| `masked_numbers` | — | F (`request_pstn_fallback`) | — | — | R |
| `notifications` | R:own, **U:own(`read_at`)** | — | R:scope | — | R |

Support reads a conversation only when a ticket references it, not by browsing. That is a data-minimisation control the DPIA relies on.

## 9. Tracking, history, safety, disputes, support

| Table / function | User | Participant | Support | Dispute | Super admin (ops) |
|---|---|---|---|---|---|
| `location_samples` | — | R:part (own job trail, post-completion); F (`job_live_position()`): the newest point since the person doing the job set off, and its age, while they are on the way or at work (rev. 2026-12-22, `20261222150000`). Written by `heartbeat` for the job its caller has begun, and by nobody else of a business | — | R:scope (evidence) | R |
| `job_events` | — | R:part | R:scope | R:scope | R |
| `sos_incidents` (rev. 2026-12-20) | R:own + F (`raise_sos`) | — (the other person on the errand learns nothing, not even that one exists) | R:scope (ops console) + F (`update_sos_incident`: acknowledge, dispatch, note, resolve, false alarm; `sos_contact_phone()` while open, audited first). Never on an errand the reader is on, or an alert they raised | — | R + F (as support, in every country, with the same exception) |
| `sos_partners` | — | — | R (name, phone) | — | R + F |
| `trip_share_links` | R:own, F (`create_trip_share`, `revoke`) | — | — | — | R |
| `get_shared_trip(token)` | **anon** with valid, unexpired, unrevoked token — the one intentional anon read | — | — | — | — |
| `disputes` | R:own, F (`open_dispute`) | R:part | R:scope | R + F (`assign`, `resolve`) | R |
| `dispute_evidence` | F (`submit_evidence`) | R:part (own submissions) | — | R:scope, never a job they were on | R |
| `dispute_info_requests` (rev. 2026-12-19, ADR-0058) | — | R:own, the side that was asked | — | R:scope + F (`request_dispute_info`), never a job they were on | R |
| `dispute_notes` (rev. 2026-12-19, ADR-0058) | — | — | — | R:scope + F (`resolve_dispute`), never a job they were on | R |
| `support_tickets`, `ticket_messages` | R:own, F (`open_ticket`, `reply`) | — | R:scope + F | R:scope | R |

## 10. Platform internals

| Object | Access |
|---|---|
| `private.idempotency_keys`, `private.outbox` | No role. Written only inside `SECURITY DEFINER` functions |
| `private.first_country_counts` (2026-12-31, ADR-0074) | No role. How many accounts chose a country, by day and by the country their phone was in; it names no account. `set_first_country()` adds to it. Finance (own countries) and super admin read it by the month through `analytics_report('first_countries_monthly')`, where a number below `ai.kpi_min_cell` is left out |
| `approvals` | Requester R:own; approvers R:scope + F (`approve`); `CHECK (approved_by <> requested_by)`. (rev. 2026-11-27) A `meet_ban` row is read by a meet moderator in scope and a super admin, never a finance officer, and signed only through `admin_meet_approve_ban()`; (rev. 2026-11-30, review of M1-PR4) never by the person it names, staff included (`payload.user_id`) |
| `ai_conversations`, `ai_messages` | User R:own (conversation list, redacted content); support R:scope (ticket-linked) |
| `ai_usage`, `ai_usage_accounts` | No client role (rev. 2026-11-03). The person reads their own allowance through `my_ai_usage()`; the concierge reserves through `concierge_begin_turn()`, made as the customer, and settles through `gateway_concierge_record_turn()` and `gateway_concierge_release_turn()`, which only the service role may call, for the person the function verified (rev. 2026-12-18). Finance and super admin read the spend through `admin_ai_usage_summary()`; support, finance and super admin list people through `admin_ai_users()` (audited, country-scoped); support and super admin change one person's allowance, credits or suspension (`admin_set_ai_quota()`, `admin_grant_ai_credits()`, `admin_set_ai_suspension()`); super admin alone moves the budget, the tiers and the switch (`admin_set_ai_budget()`, `admin_set_ai_tier()`, `admin_set_ai_enabled()`) |
| `audit.log`, `audit.kyc_access` | Super admin R via F (`audit_search`). **No role has `UPDATE` or `DELETE`, including `service_role`** — revoked explicitly, so the hash chain cannot be rewritten through the API |

## 11. Meet v5 (rev. 2026-11-26)

Design: [meet-v5-design.md](meet-v5-design.md) §2.2, §2.3, §4. **No Meet table is granted to a client role**: every read is a `SECURITY DEFINER` projection and every write a keyed verb (D15, D25), so a client cell here names functions, never a table. Each row lands in the PR that creates its objects. A function marked *stub* exists with its final signature, return shape and grants and raises `ERR_FEATURE_UNAVAILABLE` until the PR named builds it (`20261126120100_meet_v5_contract`); an admin stub already applies its roles and step-up. Every client function sits behind `private.meet_require_access` (the Meet flag, testers-only aware, then the caller's country, eligibility, guidelines, suspension and profile), and every admin function behind `has_admin_role` (aal2), with a TOTP code from the last five minutes for a change. Support has no Meet cell except the user summary's three fields.

(rev. 2026-11-27, `20261126120300_meet_v5_safety`) **Meet moderation cases** live in the shared `moderation_cases` table under six `meet_*` subject kinds (seven with `meet_tag_along`, rev. 2026-12-30), and its read policy now splits on the kind: an errands case reads exactly as before (its author, support in scope, super admin), while a Meet case is read by a meet moderator in the subject's country and a super admin only. **Not its author**: a case on somebody's Meet content would tell them they were reported. That holds for an author who is staff: a meet moderator or super admin with a Meet profile reads no case, report, evidence copy or Meet block whose subject they are, through the table or the console, nor their own full `admin_meet_user_summary()`. `moderation_queue()` leaves Meet cases out and `decide_moderation_case()` answers `ERR_MODERATION_CASE_NOT_FOUND` for one; `admin_meet_moderation_queue()` and `admin_meet_decide_case()` are their door.

| Table / function | anon | User | Support | Verification | Meet moderator | Super admin |
|---|---|---|---|---|---|---|
| `meet_testers` (schema `private`) | — | — | — | — | — | F (`admin_meet_testers()`, `admin_meet_set_tester()`), audited |
| `meet_readiness` (schema `private`) | — | — | — | — | — | F (`admin_meet_readiness()`, `admin_meet_set_readiness()`), audited. The `feature_flags_meet_readiness` trigger reads it on every write to `feature_flags` |
| `meet_get_state()`, `meet_check_in()`, `meet_accept_guidelines()`, `meet_save_profile()`, `meet_set_area()`, `meet_set_discovery_prefs()`, `meet_get_my_profile()`, `meet_submit_photo()`, `meet_remove_photo()`, `meet_reorder_photos()`, `meet_save_prompt()`, `meet_remove_prompt()`, `meet_set_discoverable()`, `meet_pause()`, `meet_set_privacy()`, `meet_delete_profile()` | — | F, own (built in `20261126120200_meet_v5_identity`; `meet_get_state()` answers with Meet off, `meet_check_in()` needs no eligibility, `meet_accept_guidelines()` is reachable with an outdated acceptance) | — | — | — | — |
| `meet_eligibility` (rev. 2026-11-26, M1-PR3) | — | — (F: `meet_check_in()`, `meet_accept_guidelines()`; read as `meet_get_state().eligibility`, never the date) | — | — | — (age and method only, through `admin_meet_user_summary()`, M1-PR4) | F (`admin_meet_correct_birth_date()`, M1-PR4) |
| `meet_age_refusal_devices` (rev. 2026-12-22, `20261222130000`) | — | — (no user id, no date) | — | — | — | — (written by `admin_meet_correct_birth_date()` to a date under 18, and by nothing else) |
| `meet_profiles` (rev. 2026-11-26, M1-PR3) | — | — (F, own: `meet_save_profile()`, `meet_set_area()`, `meet_set_discoverable()`, `meet_pause()`, `meet_set_privacy()`, `meet_delete_profile()`, `meet_get_my_profile()`; others see a card from M1-PR5) | — | — | — (through `admin_meet_user_summary()` and the queues, M1-PR4, in scope) | — (the same functions) |
| `meet_discovery_prefs` (rev. 2026-11-26, M1-PR3) | — | — (F, own: `meet_set_discovery_prefs()`, `meet_get_my_profile()`). Never staff, never analytics, never an export but the owner's (D5, §8.7) | — | — | — | — |
| `meet_photos` (rev. 2026-11-26, M1-PR3) | — | — (F, own: `meet_submit_photo()`, `meet_remove_photo()`, `meet_reorder_photos()`, `meet_get_my_profile()`; (rev. 2026-12-31, `20261231100100`) an owner may ask for a person to look at a photo, a few a day, and is not told when it waits for one for another reason) | — | — | — (the review queue, M1-PR4, in scope; the case's label says why a photo needs a person) | — (the same) |
| `meet_photo_quality_counts` (schema `private`; rev. 2026-12-31, `20261231100000`) | — | — | — | — | — | — (no role: a day, a version of the app, a result and a number, written by `gateway_meet_media_ingested()`; no person and no photo) |
| `meet_prompts` (rev. 2026-11-26, M1-PR3) | — | — (F, own: `meet_save_prompt()`, `meet_remove_prompt()`, `meet_get_my_profile()`) | — | — | — (the text queue, M1-PR4, in scope) | — (the same) |
| `meet_interest_keys`, `meet_prompt_keys` (rev. 2026-11-26, M1-PR3) | — | — (the active keys in `meet_get_my_profile().catalogue`) | — | — | — | — (reference data, changed by migration) |
| `meet_daily_set()`, `meet_get_profile()`, `meet_nearby()`, `meet_swipe()`, `meet_send_signal()`, `meet_likes_summary()`, `meet_matches()`, `meet_unmatch()` (rev. 2026-11-30, built in `20261126120400_meet_v5_discovery`) | — | F: another member is reached only through `private.meet_may_view` (discoverable, a live match, or today's lists) and `private.meet_reachable`, which re-check blocks either way, holds, an unmatch, and **both** people's Meet access on every read; one `ERR_MEET_PROFILE_NOT_FOUND` for every reason. Cards carry a distance band, never a distance or a point. `meet_unmatch()` is a way out (`meet_require_exit`). (rev. 2026-12-30) `meet_get_profile()` alone also opens between the author of a Tag along and somebody it is shown to, whose request waits with them, or with whom they have agreed to go (`private.meet_tag_along_tied`); that is no way to like or to write to each other | — | — | — | — |
| `gateway_meet_media_waiting()`, `gateway_meet_media_unanswered()`, `gateway_meet_media_ingested()`, `gateway_meet_media_failed()` (rev. 2026-12-22, `20261222140000`; rev. 2026-12-31, `20261231100000`: the answer says what the worker may measure) | — | — | — | — | — | — (`service_role` only: the `meet-media-worker` asks and reports) |
| `meet_daily_sets`, `meet_swipes`, `meet_signals`, `meet_daily_counters`, `meet_matches`, `meet_profile_view_counts` (rev. 2026-11-30, M1-PR5) | — | — (F, own: today's set, Nearby, swipes, signals, the Likes tab and matches through the functions above; a view count is a number per profile per day with no viewer, D14) | — | — | — | — |
| `dispatch_push_targets_for_kind()` (rev. 2026-11-30, M1-PR5) | — | — | — | — | — | — (`service_role` only: `notifications-worker`. A `meet_*` kind reaches devices on `meet.min_client_version`, never below 1.5.0) |
| `dispatch_mail_address()` (rev. 2027-01-01, `20261231170000`) | — | — | — | — | — | — (`service_role` only: `notifications-worker`. The confirmed address of one account at the moment of sending, or why there is none) |
| `meet_conversations()`, `meet_messages()`, `meet_send_message()`, `meet_mark_read()`, `meet_react_to_message()` (rev. 2026-11-30, built in `20261126120500_meet_v5_chat`) | — | F, the conversation's two members only, and only while the other member is still reachable (`private.meet_reachable`: blocks either way, an unmatch, holds, suspensions, both people's Meet access); one `ERR_MEET_CONVERSATION_NOT_FOUND` for every other case. A send the contact filter blocks is answered, not stored; the strike survives (D24). `peer_last_read_id` only while the peer has read receipts on | — | — | — | — |
| `meet_conversations`, `meet_conversation_members`, `meet_messages` (partitioned monthly; every partition revoked from every role as it is made), `meet_message_reactions` (rev. 2026-11-30, M1-PR6) | — | — (F, members: the functions above. No media column exists, D4) | — | — | — (a message under a `meet_message` case or report: its text through `admin_meet_moderation_queue()` and the report's evidence snapshot, in scope; never the conversation as such) | — (the same) |
| `meet_post_status()`, `meet_delete_status()`, `meet_status_ring()`, `meet_view_status()`, `meet_status_viewers()` (rev. 2026-11-30, built in `20261126120600_meet_v5_statuses_games`) | — | F: a status is read only by its poster's live matches, or also by the people who liked the poster and whom the poster has not passed when the poster chose `matches_and_admirers` (D13: no feed, no follow graph), re-checked on every read through `private.meet_reachable` both ways; one `ERR_MEET_STATUS_NOT_FOUND` for every other case. The poster reads a view count and, by name, only the viewers they already know (a live match or a super-interest sender, D14); delete is a way out (`meet_require_exit`). Text only in M1 (OD-48) | — | — | — | — |
| `meet_statuses`, `meet_status_views` (rev. 2026-11-30, M1-PR7) | — | — (F: the functions above. Files under `meet-media/<profile_id>/s/` are erased by `storage.erase_object` when a status ends or comes down) | — | — | — (a status under a `meet_status` case or report: its text through `admin_meet_moderation_queue()` and the report's evidence snapshot, in scope) | — (the same) |
| `meet_tag_alongs()`, `meet_tag_along_count()`, `meet_get_tag_along()`, `meet_my_tag_alongs()`, `meet_create_tag_along()`, `meet_ask_tag_along()`, `meet_respond_tag_along_request()`, `meet_withdraw_tag_along_request()`, `meet_cancel_tag_along()` (rev. 2026-12-30, built in `20261231180100_meet_tag_along`) | — | F: somebody else's Tag along only with the photo tick and a plan (`private.meet_require_tag_along`), and only while its author has both and takes part (`private.meet_tag_along_standing`). Blocks, holds, an unmatch, pauses, the country and errand contacts who asked not to meet are asked again on every read, in both directions (`private.meet_tag_along_sees`). The name of the place, its point and the times go to its author and the one accepted companion; everybody else reads the city, whole kilometres to an area about five kilometres across, the day and its part. Requests are read by the author alone. A waiting request that was declined, came too late, met a block, or whose Tag along or author a person of the team looks at reads `closed`, whichever it was. The list, the export and taking it back say the same of each, and it goes on reading so when the Tag along is then taken down or called off. An agreed one that Meet ends reads to both as if the other had left. Nobody is told of a report or a hold: whoever it is about reads on their own posts and requests what they read before. One's own posts and requests stay readable without the tick or a plan, and taking a request back, saying no and calling off are ways out (`meet_require_exit`). `meet_tag_along_count()` is the one thing said to a member without the tick or a plan: how many people here have an open one, at most 100, without regard to blocks, and nothing about any of them. A member with a plan whose selfie was approved gets no number, also while another main photo keeps the tick away (rev. 2027-01-01) | — | — | — | — |
| `meet_tag_alongs`, `meet_tag_along_requests` (rev. 2026-12-30) | — | — (F: the functions above) | — | — | — (one under a `meet_tag_along` case or report: the words, the kind of outing, the name of the place, the city and the times through `admin_meet_moderation_queue()` and the report's evidence snapshot, in scope; never the point on the map, nor who else asked) | — (the same) |
| `meet_game_catalogue()`, `meet_start_game()`, `meet_answer_game()`, `meet_get_round()`, `meet_daily_question()`, `meet_answer_daily_question()` (rev. 2026-11-30, built in `20261126120600_meet_v5_statuses_games`) | — | F: a round is read and answered by its conversation's two members only, while they can read the conversation; the other member's answer is shown only once both have answered, and a held or removed text is withheld. A match's daily answer is shown only after the caller's own. `ERR_MEET_ROUND_NOT_FOUND` for every other case | — | — | — | — |
| `meet_games`, `meet_game_prompts` (rev. 2026-11-30, M1-PR7) | — | — (prompts in the reader's language through the functions above; curated only, every prompt `[A]`, OD-50) | — | — | — | — (reference data, changed by migration) |
| `meet_game_rounds`, `meet_game_answers`, `meet_daily_questions`, `meet_daily_question_answers` (rev. 2026-11-30, M1-PR7) | — | — (F, members and the answerer: the functions above) | — | — | — (a free-text answer under a `meet_game_answer` case or report, in scope, as for a message) | — (the same) |
| `meet_report()`, `meet_block()`, `meet_unblock()`, `meet_blocked_profiles()` (rev. 2026-11-27, built in `20261126120300_meet_v5_safety`) | — | F, also while suspended or with outdated guidelines (`private.meet_require_safety`); a block is by Meet profile id and the list never shows an auth uid. (rev. 2026-12-22, `20261222150600`) `meet_report()` with subject `none` and reason `child_safety`: everybody Meet is open to, also without a Meet account or turned away as under 18. (rev. 2026-12-30) Subject `meet_tag_along` is a Tag along, or a request for one, which only its author may report | — | — | — | — |
| `meet_ended_chats()` (rev. 2026-12-22, built in `20261222150700_meet_ended_chats`) | — | F, own: the chats the member was in and can no longer open (ended, or the other member held, suspended or blocked), each with the other member's last message and first name, until the 30-day purge, so that somebody who left can still be reported. Also while suspended or with outdated guidelines (`private.meet_require_safety`); never how or by whom a chat was ended | — | — | — | — |
| `meet_verification_pose()`, `meet_submit_verification()` (rev. 2026-11-30, built in `20261126120800_meet_v5_verification`) | — | F, own: a pose for one's own attempt, and a submission only with one's biometric consent (`record_consent('biometric')`), for one's own issued pose, of the one file that pose waits for | — | — | — | — |
| `meet_verifications` (rev. 2026-11-30, M1-PR9; rev. 2026-12-31, `20261230230000`: `compared_photo_ids`, the photos an approval was given with) | — | — (F, own: the functions above, and through `meet_get_my_profile()` which of their photos were compared, whether a selfie waits and whether the tick is away because of the main photo. The selfie is never readable by its owner) | — | — (F: the queue, the decision and the selfie through `kyc-document-url`, in scope, never their own) | — (the same) | — (the same) |
| `meet_refresh_tick()`, `meet_main_photo()`, `meet_approve_verification()`, `meet_photo_shown_from()`, `meet_ask_for_selfie()`, `meet_may_take_selfie()`, `meet_adopt_ticks()` (schema `private`; rev. 2026-12-31, `20261230230000`, ADR-0072) | — | — | — | — | — | — (no role calls them. The tick follows the main photo inside every function that changes a photo) |
| `meet_verification_daily()` (schema `private`; rev. 2026-12-31, `20261230230100`; rev. 2027-01-01, `20261231210100`) | — | — | — | — | — | — (cron `meet-verify-daily`, by day: a selfie nobody answered for `meet.retention.verification_undecided_days` is closed and erased, unless an open under-18 or child-safety report names the person or they are on hold for such a report or case; one whose picture is not there is closed after a day) |
| `meet_purge_verifications()`, `meet_verification_held()`, `meet_may_review_verification()`, `meet_erase_selfie()` (schema `private`; rev. 2026-11-30, M1-PR9) | — | — | — | — | — | — (cron `meet-verify-purge`: selfies erased 30 days after the decision through `storage.erase_object` on `meet-verify`, later only while an open under-18 or child-safety report names the person) |
| `admin_meet_moderation_queue()`, `admin_meet_decide_case()`, `admin_meet_decide_photo()`, `admin_meet_report_queue()`, `admin_meet_report_detail()`, `admin_meet_take_report()`, `admin_meet_resolve_report()`, `admin_meet_suspend()`, `admin_meet_lift_suspension()` (rev. 2026-12-22, `20261222130400`) | — | — | — | — | R:scope + F, suspensions up to 30 days, lifting only their own; never a case or report about themselves (rev. 2026-11-30: nor a case or photo their own report is about, nor an escalated report, which is a super admin's; rev. 2026-12-22: nor taking a report they filed). A child-safety case or report comes with the whole profile as it is now. The queue and the report say who took it. Every decision needs a TOTP code within 5 min; taking a report does not | R + F, suspensions up to 365 days (the rest the same) |
| `admin_meet_approve_ban()`, `admin_meet_correct_birth_date()` (rev. 2026-11-27, built) | — | — | — | — | — | F, the ban as the second person (`meet_suspensions_check_signed` refuses a permanent row without it) |
| `admin_meet_user_summary()` (rev. 2026-12-22, `20261222130400`; rev. 2026-12-31, `20261231100300`) | — | — | R:scope, three fields only | — | R:scope (age and method; photos refused or taken down, why, and whether the system or a person decided, the latest reports by id, the note on each suspension; never the birth date, "show me" or anything the person wrote) | R |
| `meet_text_rules`, `meet_number_words` (rev. 2026-11-27, M1-PR4) | — | — (read by `private.meet_screen_text` alone: a readable filter teaches evasion) | — | — | — | — (reference data `[A]`, changed by migration) |
| `meet_digit_tails` (schema `private`; rev. 2026-11-27, M1-PR4) | — | — (one sender's last digits in one conversation, kept minutes, written by the filter) | — | — | — | — |
| `meet_safety_events` (rev. 2026-11-27, M1-PR4; partitioned monthly, no content) | — | — (written by the filter and the 18+ gate) | — | — | — (counts by kind in `admin_meet_user_summary()`, in scope) | — (the same) |
| `meet_restrictions` (rev. 2026-11-27, M1-PR4) | — | — (own, as `meet_get_state().restrictions`) | — | — | — (written by `admin_meet_resolve_report()`; listed in the user summary, in scope) | — (the same) |
| `meet_suspensions`, `meet_banned_devices` (rev. 2026-11-27, M1-PR4) | — | — (own end, as `meet_get_state().suspension`) | — (`suspended_until` in the three-field summary) | — | — (F: `admin_meet_suspend()`, `admin_meet_lift_suspension()`, in scope) | — (F, and `admin_meet_approve_ban()`) |
| `meet_reports`, `meet_report_evidence` (rev. 2026-11-27, M1-PR4) | — | — (F: `meet_report()`; the reporter cannot read reports back, theirs included, and the subject is never told) | — | — | — (`admin_meet_report_queue()`, `admin_meet_report_detail()`, `admin_meet_take_report()`, `admin_meet_resolve_report()`, in the subject's country) | — (the same) |
| `meet_collect_personal_data()`, `meet_erase_account()`, `meet_purge_evidence()` (schema `private`; rev. 2026-11-30, M1-PR8, `20261126120700_meet_v5_lifecycle`) | — | — (the person's own Meet data reaches them only inside the data export `collect_personal_data()` builds for their request: their own rows, never the other member's messages or answers, never a like or report about them, never anybody's "show me", D5, D14, D25, §8.7) | — | — | — | — (no staff function reads them: `erase_account()` and `meet-daily` call them, service side) |
| `admin_meet_verification_queue()`, `admin_meet_decide_verification()`, `admin_meet_verification_access()` (rev. 2026-11-30, built in `20261126120800_meet_v5_verification`) | — | — | — | R:scope + F, never their own: aal2; a decision or opening a selfie needs a TOTP code within 5 min, and opening one writes `audit.kyc_access` before the path is returned (rev. 2026-12-31, `20261230230000`: a yes may name the photos that were shown; one that is not this member's, or a main photo that is not among them, is refused. A yes that names none counts for the photos that were in the queue when this person first read it after the selfie came in) | R:scope + F, never their own (the same) | R + F (the same) |

## Storage bucket policies

| Bucket | Client upload | Client read | Staff read |
|---|---|---|---|
| `avatars` | own path, image types, ≤ 2 MB | public | — |
| `request-media` | own request, draft or open | participants + matched providers (via signed URL from feed) | support/dispute scope |
| `chat-media` | participants, via `send_message` path | participants | support/dispute scope |
| `proofs` | assigned provider, active job | participants (EXIF-stripped rendition only) | dispute scope |
| `receipts` | assigned provider, item-float jobs | participants | finance, dispute scope |
| `dispute-evidence` (rev. 2026-12-19, ADR-0058) | own `<dispute_id>/<uid>/<uuid>.(jpg\|png\|webp)`, a party to a dispute that is open or under review, inside their side's evidence window, 10 MiB, at most `dispute.evidence_max_files` (10) files a person | **own folder only**: the other side's files never (owner, 2026-12-19), however the reader is otherwise entitled | dispute officer in scope who was not on the job, super admin; erased `dispute.evidence_retention_days` after the dispute ends |
| `kyc-docs` | **own path via signed upload URL** | **none — no client read policy exists** (spec) | Verification Officer via `request_document_access` and the `kyc-document-url` Edge Function, audited, TOTP code within 5 min |
| `meet-inbox` (rev. 2026-11-27, Meet v5) | own `<uid>/<uuid>.(jpg\|png\|webp)`, Meet-eligible callers only, 8 MB, at most `2 × (meet.photos.max + 1)` files at a time; unsubmitted files erased after a day | **none**, the uploader included; read and deleted by `meet-media-worker` | none |
| `meet-media` (rev. 2026-11-26, Meet v5) | **none**: written by `meet-media-worker` only, under `<profile_id>/` (no auth uid in any path) | `private.meet_media_visible_to`: the owner (pending and rejected too), and approved photos for a viewer whom `meet_may_view` or (rev. 2026-12-30) a Tag along (`private.meet_tag_along_tied`) admits and who passes the Meet access check, per request through the authenticated endpoint; **never a signed URL** (Storage's sign operations are refused to both, rev. 2026-11-27) | `meet_moderator` and super admin in country scope, signed URLs of at most 300 s; report evidence under `<profile_id>/e/<report_id>/` (rev. 2026-11-27) to them alone, and only while a report's evidence names it. (rev. 2026-11-30, M1-PR9) A verification officer in scope reads a profile's photos while an attempt of that profile waits for review, never their own. Photo statuses under `<profile_id>/s/`: the poster and staff in scope while it waits or is live, its audience (`meet_status_audience`) only while it is live and unexpired, never signed but by staff |
| `meet-verify` (rev. 2026-11-30, Meet v5 M1-PR9) | own `<uid>/<verification_id>.jpg`, only for one of the caller's issued poses not yet expired, Meet-eligible callers with `meet.photo_verification` on | **none** | verification officer and meet moderator in scope, super admin, never their own: through `kyc-document-url` (`subject: meet_verification`, 300 s), after `admin_meet_verification_access` writes `audit.kyc_access`. Erased 30 days after the decision |

All uploads: size and MIME limits per bucket, malware scan and image re-encode before the file becomes readable (spec).

## Realtime channel authorisation (RLS on `realtime.messages`)

| Channel topic | Who may join | Carries |
|---|---|---|
| `user:{user_id}` | that user | notifications, wallet updates, job banner; `sos.raised` and `sos.updated` for an SOS they raised (rev. 2026-12-20) |
| `request:{request_id}:customer` | the customer | offer summaries from **all** providers, status changes |
| `request:{request_id}:provider:{provider_id}` | that provider | **their own thread only** — never a rival's amount |
| `job:{request_id}` | participants, from `assigned` until completion | live location (Broadcast), typing, call events, status; never anything about an SOS (rev. 2026-12-20) |
| `ops:sos` (rev. 2026-12-20) | everybody who works the SOS queue, with a second factor: super admin, support agent, and country admin (whom `has_admin_role` admits wherever support is asked for) | `sos.raised`, `sos.updated`, `sos.escalated`: the alert's id and nothing else, never a person, a place, the errand, a country or a status, because a topic has no country scope and cannot be kept from a desk member on the errand; the console re-reads each alert through `sos_incidents_read`. Receive only: no client may send on an `ops:` topic. Still open: a desk member on the errand hears that an alert they cannot read was raised and changed, and super admins and staff of every country can tell from that alone that it is theirs (owner, D1 against D3) |
| `meet:{conversation_id}` (rev. 2026-11-30, Meet v5 M1-PR6) | its two members, while the conversation is open and Meet chat is open to them (flag, eligibility, barred phone, guidelines, suspension); never staff | `meet.message`, `meet.read`, `meet.reaction`, `meet.closed` (server, ids only); `meet.typing` (client) |
| `org:{org_id}:fleet` | owner/dispatcher | fleet positions, dispatch events |

All channels are private (`private: true`); public channels are not used anywhere.

> **Built 2026-09-18** as `private.may_join_topic(topic)`, with SELECT and INSERT policies on
> `realtime.messages` that call it. `user`, `request:*:customer`, `request:*:provider:*`, `job:*`
> and `ops:sos` are implemented; `org:*:fleet` waits for the organisations table. Two deviations
> from the table above, both recorded here rather than silently: `message_reads` moves through
> `mark_read()` instead of the column grant, because a column grant cannot create the row it
> updates and no client may insert one; and the marker never moves backwards, so two devices
> reading the same conversation cannot make the unread badge flicker.


## pgTAP obligations

For each table: one **allow** test per non-`—` cell and one **deny** test per role that is `—`, asserted by SQLSTATE (S-13 method). Plus these named deny tests, each of which maps to a spec rule or a spike finding:

| Test | Rule |
|---|---|
| User updates own `trust_level` → `42501` | S-13 finding 1 |
| Customer updates `requests.status` / `agreed_amount_minor` → `42501` | State and money server-owned |
| Customer edits a request after `draft` → denied by `WITH CHECK` | Drafts only |
| Provider selects another provider's offer → 0 rows | Competitive invariant |
| Provider selects all open requests by table → 0 rows | Feed only via matching |
| Anyone selects `jobs.pickup_pin_hash` → `42501` | PIN secrecy |
| User reads own `kyc-docs` object → denied | Upload-only bucket |
| Support reads a conversation with no linked ticket → 0 rows | Data minimisation |
| Approver approves own request → `CHECK` violation | Four eyes |
| `service_role` updates `audit.log` → `42501` | Hash chain integrity |
| Unauthenticated call to any F → `28000`, not `22P02` | S-13 finding 2 |
| Admin claim present but `aal1` → denied | MFA mandatory for admins |

## Revisions

**2027-01-01** (`20261231210100`, all server parts of 1.7 tried together). Nobody reads about anybody they
could not read about before. §4: while its provider is suspended, the approval of an ID number is taken back by
a super admin alone. `kyc_decided_steps()` keeps what was approved for somebody suspended until 90 days after the
suspension, for the same staff as before. §11: the number of `meet_tag_along_count()` is for people who do not
take part, so a member whose selfie was approved and whose plan includes Tag along gets none, whatever their main
photo is. A selfie nobody answered also waits while its owner is on hold for a report or a case about an age or
about child safety. The person's own data export has the kind and the country of their ID with the name and the
birth date of the form, and not the number.
**2026-12-30** (Tag along in Meet, `20261231180000` to `20261231180300`, switched off). §11 gains a row for
its nine functions and one for its two tables, which no role can read. Two reads that exist reach further,
and only between the people of a Tag along (`private.meet_tag_along_tied`): `meet_get_profile()` and the
approved photos in `meet-media`. `moderation_cases` has a seventh Meet kind, `meet_tag_along`, read by the
people who read the other six. While `meet.tag_along` is off nobody reads anything more than before.
In the same change `change_my_country()` takes three real changes a day, and the six hours between two areas
of `meet_set_area()` go on in the next country.
**2026-12-31** (ADR-0074, `20261231110000` to `20261231110400`, owner). Ordering at home from abroad. §3:
a personal errand can name who will be at the place, in the table and under the policy a business
errand has: the same people read it, and the provider from the same moment, when the errand is paid
for. The name and number are in the customer's data export and go with the account. §10 gets a row for
`private.first_country_counts`, numbers without accounts, and §2 says how `profiles.country_code`
changes. New function: `set_first_country()`, for the caller's own profile. An errand whose pickup or
drop-off lies outside its country is not published (`ERR_PLACE_OUTSIDE_COUNTRY`), whoever asks.
**2026-12-31** (`20261231100000` to `20261231100300`, ADR-0073). §11: a member may ask for a person to look at
a photo or a photo status of their own, six a day for both together, and nobody else sees it before that
person said yes. The case tells the reviewer why it needs a person. Its owner reads that it is in review, as
for any other photo. Of a refused photo the moderators read whether the system or a person decided.
`private.meet_photo_quality_counts` counts how photos came out, by day and version of the app; it names no
account and no photo, and no role reads it. Nobody reads more about a member than before.
**2026-12-31** (`20261230230000`, `20261230230100`, ADR-0072). §11: the blue tick belongs to the photos a
selfie was compared with. No role gains a right: `meet_verifications` and `meet_profiles` stay readable
through functions alone, the member learns which of their own photos were compared
(`meet_get_my_profile()`), and staff may say with a decision which photos they were shown. A daily job
closes the selfies nobody answered.
**2026-12-30** (ADR-0070, `20261230210000` to `20261230210600`, owner). §4: an ID is sent in one call,
`submit_identity()`, and an approval can be taken back. `reopen_kyc_step()` is for whoever may decide
the step, by the same rules and with a TOTP code within 5 min, and does what a refusal does: the
number goes off file and the person is asked again. `kyc_decided_steps()` lists the decisions of the
last 90 days without a number or a file. `get_kyc_step_payload()` gets the row it lacked: both steps
of an ID now answer with the whole ID, so opening the page of the photo is written down as opening the
number, and the name with the birth date gets a line of its own. The name and the birth date on
`kyc.identity_documents` are sealed like the number, and no role reads them. "One ID, one account"
goes by the country that issued a passport or a driver's licence once the person has named it, by
the holder's countries where only one of two named it, and sees Rwanda's three cards of the national
register as one kind. A number is letters A to Z and digits, so what an officer reads is all there
is. Somebody whose number is approved has one answer to every other number, on file or not.
**2026-12-30** (`20261230200000`). §1: `admin_overview()` counts the Meet selfies that wait for a
decision and says how long the oldest has, to the roles that decide them. Nobody new reads a selfie, or
whose it is.

**2026-12-22** (`20261222130000`, owner). An under-18 date at `meet_check_in()` shuts Meet and the
meet-up list to that account and bars no phone: `meet_age_refusal_devices` is written by a staff
correction only. After 30 days the account may check in again.
(M2, `20261222130100`) §5: `reports` is read by column, a meet-up report not from the table by
anybody, staff included, and none by the person it is about; `moderation_cases` gets its own row,
and a case about a meet-up is no longer read by its host. New functions: `report_meetup()` for
anybody who can reach the meet-up, and `user_report_queue()`, `resolve_user_report()` and
`moderation_case_detail()` for support and super admin in scope. Every decision on a report or a case
now needs a TOTP code within 5 min, and an escalated one is a super admin's.
(M3, `20261222130200`) §5 gets a row for meet-ups. The people going still open one that staff took
down, as cancelled and without its description or its host's name; its host and everybody else do
not, as before. The meet-ups of a host on hold are shown to the people going and the host alone, and
somebody refused or suspended reads nobody's name.
(Item 10, `20261222130400`) §11: Meet staff gain `admin_meet_take_report()`, and read more where
RB-17 asks them to look: the profile as it is now beside a child-safety report or case, whose
content a case is about, and in a person's summary what an appeal needs. Nobody new reads any of it.
(C16 and D6, `20261222130500`) §3 gets a row for `private.org_email_invitations`. A business invites by
email address; an invitation is a row of `organization_members` only once it is accepted, so the
business, which reads that table with the account ids in it, never sees who an address belongs to.
`invite_member_by_phone()` refuses everybody. Closing an account removes the invitations it sent.

**2026-12-21** (OD-79, `20261221120000`). Every account gives a phone number for Suskii's own
staff to reach it on. `private.contact_phones` (§2) holds it sealed, with its blind index and its
masked form, and grants nothing to any role: the person writes it through `set_contact_phone()` and
reads it back masked through `my_contact_phone()`, and `profiles.contact_phone_set_at`, which says
whether there is one, has no client grant. The full number leaves the database in two places:
`sos_contact_phone()`, which now reads it first and falls back to the number an account signed in
with, and the owner's own data export. Staff find an account by its exact number through
`admin_user_search()`, by blind index (the last digits still match only the number an account signed
in with), and `admin_onboardings_list()` shows the number masked instead of the raw sign-in number.
Providers, customers and Meet members never see it: business invitations keep matching the sign-in
number, and an invited member is still shown as the mask of the number the owner typed.

**2026-12-20** (owner decisions D1 to D3, `20261220170000`). An SOS reaches the person who raised it
and Suskii's staff, nobody else. `sos_incidents` loses its Participant read: the other person on the
errand learns nothing about an alert, not its status, its place or the desk's note, and not that one
exists, and nothing about it goes to `job:{request_id}`. The raiser hears on their own
`user:{user_id}` topic instead. `ops:sos` widens from super admins to every role the staff branches
of `sos_incidents_read` admit, so the whole desk hears a new alert at once; since a topic cannot be
scoped by country, or kept from a desk member who is on the errand, it carries the alert's id and
nothing else, and no client may send on it.
Support gains `sos_contact_phone()`: the raiser's number, only while the alert is open and only in
the agent's countries, with the audit row written before the number is returned. Staff on the
errand, super admins included, neither read the alert nor work it, the rule disputes keep (a
provider who is also on the desk is a party first), and nobody works an alert they raised. The User
cell gains the `R:own` it always had, and the Support cell's `R:scope` and verbs now say what the
policy and `update_sos_incident` do.

**2026-12-19** (ADR-0058, `20261219150000`–`20261219150400`). Dispute evidence. §9 gains
`dispute_info_requests` and `dispute_notes`, and the storage table gains `dispute-evidence`. One row
changes: `dispute_evidence` is read by staff only through `dispute_officer_may_read`, the rule the
bucket uses: a dispute officer in scope who was not on the job (a provider who is also a dispute
officer is a party first). Support loses the row read it had since 20260922120700, so the rows and
the files now answer the same people. The other side's evidence is never shown to a party, whether
as a file or as a row (owner, 2026-12-19: only the admin sees both); a party learns only how many
items the other side filed (`get_my_dispute`). `disputes` stays readable by both parties
column-for-column, which is why the officer's own note moved to `dispute_notes`.

**2026-11-30** (Meet v5 M1-PR8, `20261126120700_meet_v5_lifecycle`). §11 gains a row for the three private lifecycle helpers. No table, policy or grant changes and nobody gains or loses access: the export is the owner's own data, the erasure pseudonymises `meet_reports` (an open report keeps the subject's uid, which is what places it in a meet moderator's country scope; an open report with no subject keeps the reporter's for the same reason), and evidence past `retain_until` is purged with its `e/<report_id>/` copies.

**2026-11-30** (Meet v5 M1-PR5, `20261126120400_meet_v5_discovery`). §11 gains the discovery and match tables (all functions-only), the eight discovery and match functions are built, and `dispatch_push_targets_for_kind()` (service role) is new. One shared row changes: `notification_preferences.category` widens to `social` and `social_nudges`; nobody gains or loses access.

**2026-11-27** (Meet v5 M1-PR4, `20261126120300_meet_v5_safety`). §11 gains the safety tables (all functions-only) and the console functions are built. Three shared rows change: `blocks` hides a Meet block from its blocker (D15), from support and from a moderator it blocks; `approvals` gives a `meet_ban` row to a meet moderator in scope rather than a finance officer; `moderation_cases` splits its read policy by subject kind (prose under §11). The `meet-media` row gains the evidence folder.

**2026-11-26** (Meet v5 M1-PR2, `20261126120100_meet_v5_contract`). §11 is new: the two gating tables (testers and the readiness checklist, both private and super-admin only) and every M1 client and admin function, most of them stubs. Nothing in §§1–10 changed.

**2026-11-26** (Meet v5 M1-PR1, `20261126120000_meet_v5_enum_values`). A sixth admin role, `meet_moderator`, and a Meet moderator column in §1. `remote_config` and `config_changes` gain the rows they never had; who may read them did not change for the five existing roles. Nothing in §§2–10 admits the new role.

**2026-10-13** (audit 2026-10-13, part 2). The rows below described a system that changed underneath
them; each had a waiver in `supabase/tools/rls-matrix-waivers.json` naming the correction, and the
correction is now made here instead, so the waivers are gone. Nothing about who may do what changed.

| Was | Now | Why |
|---|---|---|
| `get_document_url` | `request_document_access` + Edge Function `kyc-document-url` | The database writes the access row as the officer; only then does the service role sign, for 60 s. Since Z.11 it also needs a TOTP code within five minutes |
| `get_my_verification` | `get_my_kyc_profile` | The second of the two names the matrix gave is the one that shipped |
| `resolve_payout_account` | gateway-side name enquiry | Not a client function: the result arrives from the gateway |
| `review_queue` | one queue per surface | KYC, business verification, disputes, fraud, moderation, tickets, config changes |
| `get_wallet` | `my_balances`, `available_balance`, `my_wallet_transactions` | A balance and what is spendable from it are different questions |
| `get_price_breakdown` | the payment row's columns | The breakdown is stored once, when the payment starts |
| `attribute_referral` | `claim_referral_code` | Renamed; same before-first-job rule |
| `category_country_settings` | `countries.config` and the country pack | Never built as a table; the go-live gap check reads it there |
| `referral_attributions` | `referrals` (+ `referral_commissions`) | Attribution is the `referrals` row; UNIQUE on the referee keeps it single-level |

