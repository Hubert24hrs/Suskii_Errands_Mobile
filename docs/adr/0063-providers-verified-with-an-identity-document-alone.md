# ADR-0063: Providers are verified with an identity document alone, with no police clearance by default

| | |
|---|---|
| Status | Accepted; the number rule and the kinds of ID in decision 3, and the single function for a number in decision 6, superseded by ADR-0070 (2026-12-30) |
| Date | 2026-12-21 |
| Deciders | The owner, 2026-12-21: "you can remove the police consent form for service providers, the service providers can be verified by submitting any valid Identification card" (spelling corrected). Claude Code built it the same day |
| Supersedes | The `police_clearance` step in **ADR-0062 decision 1** (the default list). Every other decision in ADR-0062 stands: the officer's review, one identity per account, no swapping an approved number, ID kinds from the country pack, no customer ID number |
| Related | ADR-0062, OD-09 (police-clearance recency), OD-13 (identity vendor), RB-05 (KYC runbook), RB-08 (country go-live), migration `20261221110000_provider_id_only.sql`, pgTAP `144_provider_id_only_test.sql` and `145_kyc_steps_own_function_test.sql` (and `143`, `61`, `91`, `22`, `109`), `supabase/tools/check_production_reference.sql`, ADR-0007 (sealed fields, blind indexes), risk register R-16 (downgraded) and R-37 (added) |

## Context

ADR-0062 made a provider's default steps the typed ID kind and number (`government_id`), a photo
of the ID (`id_document_capture`) and a police clearance (`police_clearance`). No environment
configures `remote_config` `kyc_steps_provider`, so that default is what every applicant was
asked for, and the app and the website draw exactly the steps `get_my_kyc_profile` returns.

The police step could not be completed by anybody. `submit_police_clearance` refuses an account
that has not recorded the `criminal_record_check` consent (`20261012130000`), and neither client
records it: the app's consent checkbox and the website's agreement line only enable the form, and
nothing calls `record_consent`. So `submit_kyc_for_review` answered `ERR_KYC_INCOMPLETE` to every
applicant and **no provider could be verified**, which is audit R.15's failure again by another
route.

The owner then decided that the police step goes and that a provider is verified by submitting any
valid identification card. Nigeria's pack already accepted five kinds (NIN, BVN, voter's card,
driver's licence and passport). Rwanda's accepted two (national ID and passport).

## Decision

1. **A provider's default steps are two**: `government_id` and `id_document_capture`. The officer
   holds the typed number against the photo, as ADR-0062 decided. A configured
   `kyc_steps_provider` row, global or for one country, still wins, so a country can ask for
   `police_clearance` again without a migration. The development seed's list is the default.
2. **A country that asks for a police clearance needs the clients to record the consent first.**
   Until the app and the website call `record_consent('criminal_record_check', …)` when the
   provider agrees, nobody applying through them can complete a list naming `police_clearance`.
   This is written down, not fixed: no country asks for the step now.
3. **Rwanda also accepts a driver's licence** (`drivers_licence`, Nigeria's name for it), added to
   the end of `config.client.accepted_id_types`. The app, the website and the console already label
   it, `private.canonical_id_type` already maps its spellings, and the server has no number rule by
   kind (4 to 40 characters once spaces, dots, slashes and dashes are dropped), so no client release
   is needed.
4. **Standing worked out under the old list is corrected once.** `provider_verification` is derived
   from the steps and recomputed only when a step is decided or a profile is submitted. The
   migration marks `verified` anybody whose standing the steps produced (`pending`, `in_review`,
   `rejected` or `expired`) and every one of whose required steps is now verified, counting an
   approved ID number only when the number is on file (decision 6). Nothing is moved down, and
   `unverified`, `suspended` and `verified` are left alone.
5. **The police-clearance machinery stays**: `submit_police_clearance`, `kyc.police_clearances`, the
   officer's decision on it, its expiry and OD-09's maximum age, so that configuration alone can
   bring the step back.
6. **A step that has its own function is sent only through it, and an approval needs what is on
   file** (the review of 2026-12-21). `submit_kyc_step` took any kind, so the ID number, the police
   clearance and the face checks could each be put in the officer's queue without the function
   that checks them. A verified provider could reopen their approved number and swap it, which
   freed it for a second account; an applicant could be approved with no number on file; and a
   police clearance went in without its consent. With the police step gone the ID number is what a
   verified provider stands on, so `submit_kyc_step` now takes only `id_document_capture`,
   `vehicle_documents`, `credentials`, `address` and `guarantor`, and refuses the rest with
   `ERR_INVALID_ARGUMENT`. `decide_kyc_step` refuses to approve an ID number with no
   `kyc.identity_documents` row, or a police clearance with no certificate waiting for the
   decision, with `ERR_KYC_STEP_INVALID`; rejecting either still works. Only a step sent through
   `submit_kyc_step` before this migration can be in that state.

## Consequences

- A provider can be verified: the ID number, the photo of the ID and an officer's approval of
  both. The change is on the server, so it reaches the apps that are already installed.
- One of the checks ADR-0062 listed against somebody passing with another person's ID card is gone.
  What remains is the photo of the ID, the officer's review, one identity per account and the fraud
  flags. Contracting an identity vendor (OD-13) is still the remedy. One identity per account and
  the rule against swapping an approved number now have a single door, `submit_identity_document`
  (decision 6).
- A caller that sent the ID number, the police clearance or a face check through `submit_kyc_step`
  is refused. No version of the app or the website ever did: from M9.8 on they send the first two
  through their own functions and the others not at all. The admin console's end-to-end seed did,
  and sends the photo of the ID instead. A step already in review with nothing on file can only be
  rejected; how many exist on staging and production is not known here.
- `supabase/tools/check_production_reference.sql` asserts Rwanda's three kinds and the two-step
  provider list on a database built from the migrations alone. The dev seed rewrites Rwanda's pack
  and writes a provider list of its own, so pgTAP cannot see what the migrations ship.
- No criminal-record data (data-flow class C) is collected by default any more. The DPIA, the
  privacy policy and the Play data-safety declaration still describe it as collected; changing
  them is counsel's and the owner's call, and over-stating what is collected is the safer error.
- A future approved change to Rwanda's `config.client` replaces the whole object (RB-08), so it
  must restate `drivers_licence` or the licence is refused again.
- Ask Suskii's facts and the marketing website's provider requirements now say what is asked.
  They reach people only when the `concierge` function and the website are deployed.
- The RB-08 go-live gate for a police-clearance recency rule (OD-09) applies only to a country
  that configures the step.

## Alternatives considered

- **Keep the police step and make the clients record the consent.** That would have unblocked
  verification too, but the owner decided against the step itself, and it would have needed an app
  release before anybody could be verified.
- **Leave the default and write a `kyc_steps_provider` row through a config change.** Production is
  built from the migrations and has no row, so the default is what every environment uses. Changing
  it here fixes all of them at once, under test. A row stays available for a country that wants a
  different list.
- **Accept any kind of ID in every country.** "Any valid identification card" is read as any card
  the country's pack accepts. The pack is what lets `submit_identity_document` refuse a kind that
  cannot exist there (a BVN in Rwanda) and what keeps one identity to one account across
  spellings. Rwanda's list gains the driver's licence. Nigeria's already names five kinds.
