# ADR-0062: Providers are verified by an officer reading what they sent, until an identity vendor is contracted

| | |
|---|---|
| Status | Accepted; the `police_clearance` step in decision 1 superseded by ADR-0063 (2026-12-21); the kinds of ID in decision 4, and what makes two numbers one in decision 3, superseded by ADR-0070 (2026-12-30) |
| Date | 2026-12-20 |
| Deciders | The owner, 2026-12-15 (launch decisions): "providers verified by manual officer review (remove selfie step until a vendor; fix payout-account step)", and "remove customer ID verification". Claude Code built it on 2026-12-20 after audit R.15 found that no provider could be verified on the new production project |
| Related | OD-13 (identity vendor), RB-05 (KYC vendor runbook), audit R.15 (`docs/audit/AUDIT-2026-12-20.md`), migration `20261220160000_provider_verification_by_officer.sql`, pgTAP `143_provider_verification_test.sql`, ADR-0007 (sealed fields, blind indexes) |

## Context

A provider can go online only when `private.is_active_provider` holds, and that needs
`provider_verification = 'verified'`, which needs every step in `private.required_kyc_steps`
approved. A production project is built from the migrations alone, so it has no
`remote_config` row for `kyc_steps_provider`, and the function's fallback list applied. That list
included `provider_facial`, a face match against the ID that only an identity vendor can perform.
No vendor is contracted (OD-13). **On the new production project no provider could ever have been
verified**, so no provider could have gone online and no errand could have been done. Staging
hid this: its seed configures the steps, and its test providers are verified directly.

Two more faults sat behind the first:

- `submit_identity_document` sealed the ID number and indexed it for one-identity-one-account
  (ADR-0007), but no review step was queued for it, so it never reached an officer.
- `get_kyc_step_payload` could not return it, so an officer holding the ID photo had nothing to
  compare it with.

The ID kinds were also Nigeria's everywhere: the app and website pickers offered NIN, BVN, voter's
card, driver's licence and passport to everyone, and the server accepted any string.

## Decision

1. **Provider steps default to three**: `government_id` (the typed ID kind and number),
   `id_document_capture` (a photo of the ID) and `police_clearance`. `remote_config`
   `kyc_steps_provider` still overrides the list, and the migration strips `provider_facial` from
   any configured list. The face step comes back only by configuration, once a vendor is contracted
   and RB-05 is followed.
2. **The typed number goes to review.** Submitting it queues the `government_id` step as
   `in_review`. A verification officer reads the kind and number through `get_kyc_step_payload`,
   behind the existing gates: TOTP within five minutes, a reason code, no self-review, the officer's
   country scope, and the audit rows written before anything is returned. The officer holds the
   number against the ID photo.
3. **One identity, one account.** The blind index is unique per country, kind and number. Until a
   number is approved, sending a different one replaces it. A rejected number is let go, by trigger,
   so its true owner can use it. **Once approved, its holder cannot swap it** (`ERR_KYC_STEP_INVALID`):
   a swap would free a verified identity for a second account.
4. **ID kinds are the country pack's own.** The accepted kinds are
   `countries.config.client.accepted_id_types` under the pack's names (Nigeria: `nin`, `bvn`,
   `voters_card`, `drivers_licence`, `passport`; Rwanda: `national_id`, `passport`).
   `private.canonical_id_type` maps spelling variants and common aliases to them, and treats `nin`
   and `national_id` as the same document. Anything else is refused with `ERR_INVALID_ARGUMENT`.
   The pickers on the app and the website follow the pack.
5. **Customers are not asked for an ID number.** The customer-side lookup fails with
   `featureUnavailable` in the app and on the website. `customer_verification_required` stays false.

## Consequences

- Identity is checked by a person's eye, without liveness or a face match. Someone holding another
  person's ID card and number could pass. What stands against it: the ID photo, the police
  clearance, the officer's review, one identity per account, and the fraud flags. This is the
  reason to contract a vendor (OD-13), not a reason to wait for one.
- Verification needs staff. With no self-review, at least two verification officers must exist
  in each country before providers can be verified there. RB-08 step 0 creates the first admins.
- Known limits, accepted:
  - Uniqueness is per kind. One person could register their NIN on one account and their
    passport on another. An officer comparing names and photos is the check.
  - A provider who resubmits an already approved step keeps their standing while it is reviewed
    again.
- If an identity vendor is contracted later, the face step returns by configuration, and the
  officer's review becomes the fallback for what the vendor cannot match.
