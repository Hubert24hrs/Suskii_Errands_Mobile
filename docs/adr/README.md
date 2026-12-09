# Architecture Decision Records

Every major technical decision gets an ADR (spec: `agent_claude_code.output_instructions`). An ADR is short, dated, and immutable once accepted: to change a decision, write a new ADR and mark the old one `Superseded by ADR-xxxx`.

## Status values

| Status | Meaning |
|---|---|
| `Proposed` | Written, not yet ratified. Blocked on a client decision, counsel opinion or spike result |
| `Accepted` | In force. Code and contracts must follow it |
| `Superseded` | Replaced; the header names the replacement |
| `Deprecated` | No longer applies and has no replacement |

## Process

1. Copy [0000-template.md](0000-template.md) to `NNNN-short-kebab-title.md` using the next free number.
2. Fill in context, decision and consequences. Cite evidence: a `docs/research/` section, a spike result, or a vendor document.
3. Add a row to the index below.
4. `Proposed` ADRs list what unblocks them. When it arrives, flip the status and date it.

## Index

| ADR | Title | Status | Decision ref | Unblocked by |
|---|---|---|---|---|
| [0001](0001-wave-1-countries.md) | Wave-1 countries: NG live, KE/GH/ZA/UG beta | Accepted (2026-10-12, OD-07) | D-01 | — |
| [0002](0002-funds-hold-model.md) | Hold funds in our ledger, release via gateway transfers | Proposed | D-02 | Counsel (OD-12), spike S-12 |
| [0003](0003-gateway-fee-bearer.md) | Merchant bears gateway fees; allocate to the provider in the ledger | Accepted | D-03 | — |
| [0004](0004-flutterwave-v3.md) | Build on Flutterwave v3, not the v4 beta | Accepted | D-04 | — |
| [0005](0005-identity-vendor-smile-id.md) | Smile ID as the primary identity vendor | Proposed | D-05 | Spike S-05, vendor contract |
| [0006](0006-llm-model-routing.md) | Model IDs in remote config; routing chosen by evals | Accepted | D-06 | — |
| [0007](0007-encryption-without-pgsodium.md) | Vault + application envelope encryption; no pgsodium | Accepted | D-07 | — |
| [0008](0008-supabase-region.md) | Supabase region: London, provisional | Proposed | D-08 | Spike S-01 |
| [0009](0009-location-transport.md) | Realtime Broadcast for live location; sparse DB heartbeat | Accepted | D-09 | Validated by S-11 |
| [0010](0010-client-package-exclusions.md) | Client packages we will not adopt | Accepted | D-10 | — |
| [0011](0011-chart-of-accounts.md) | Extend the spec's ledger accounts with gateway assets and two expense accounts | Accepted | Phase 1 money flows | — |
| [0012](0012-ai-tools-act-as-user.md) | The AI service and voice agent act with the end user's JWT, never the service role | Accepted | Phase 1 C4 / threat model | — |
| [0013](0013-backend-foundation-before-contracts-v1.md) | Build the backend foundation before contracts v1; pre-contract migrations editable until a shared environment applies them | Accepted | Timeline §6, user approval | S-02 confirms platform assumptions |
| [0014](0014-marketplace-core-before-contracts-v1.md) | Build the marketplace core before contracts v1, on ADR-0013's terms | Accepted | Phase 2 complete, Phase 3 on the critical path | — |
| [0015](0015-environments-from-the-define-file.md) | One define file per environment drives the app on both platforms | Accepted | Store-readiness goal (2026-09-27) | First `mobile-native` / `mobile-ios` runs |
| [0016](0016-aurora-design-system.md) | "Aurora": a dark-first design system driven by one token set | Accepted | Store-readiness goal (redesign) | — |
| [0017](0017-store-identity-and-release-signing.md) | Store identity, signing and the release pipeline | Accepted | Store-readiness goal | Client confirms the app id (OD-26) |
| [0018](0018-field-encryption-in-the-database.md) | Field-level encryption inside the database: a Vault-held KEK and wrapped data keys (makes ADR-0007 concrete) | Accepted | Access notes; CR-06/CR-08; audit Y.19 | KMS once GCP billing exists (action 1) |
| [0019](0019-brand-from-the-logo.md) | The brand comes from the Suskii Errands logo: icon, in-app logo, palette (supersedes ADR-0016's palette only) | Accepted | Owner supplied the logo (2026-10-24) | Store screenshots retaken (RB-15) |
| [0020](0020-suskii-meet.md) | Suskii Meet: social meet-ups designed around who can see what | Accepted | Owner request (2026-10-24) | Client: attendee chat, paid events, age limits |
| [0021](0021-verification-for-providers-only.md) | Identity verification is for service providers; Google and Apple sign-in, with the country set once | Accepted | Owner decision (2026-10-24) | OAuth clients per platform (client action 9) |
| [0022](0022-nearest-providers-first.md) | The nearest providers first, a Google Map for the pickup, and Nigeria's 37 states as service areas | Accepted | Owner request (2026-10-24) | Maps key and billing (RB-15) |
| [0023](0023-web-hosting-on-cloudflare.md) | Host the three websites on Cloudflare (OpenNext on Workers), the admin console behind Cloudflare Access | Accepted | Owner decision (2026-10-24), infra I-2 | Domain (action 18), Cloudflare account, production backend |
| [0024](0024-concierge-as-an-edge-function.md) | Ask Suskii runs as a Supabase Edge Function calling Vertex AI (amends ai-design §3's Cloud Run placement) | Accepted | Go-live goal item 5 (2026-10-26) | Voice, which needs a long-running worker |
| [0025](0025-direct-payment-launch.md) | Launch with direct payment: customers pay providers, the app moves no money (Confirm hire, goods cap, email and Google sign-in) | Accepted | Owner decision (2026-11-21) | Nothing; in-app payments return with OD-29 |
| [0026](0026-meet-v5-social-layer.md) | Meet v5: an 18+ social layer inside the errands app, with D1–D25 (extends ADR-0020) | Accepted (2026-11-26, owner's answers to OD-39, OD-40, OD-41) | Owner spec v5 and decisions (2026-11-25); [design](../plan/meet-v5-design.md) | Counsel on OD-37, OD-38, OD-42, OD-50 (defaults ship meanwhile) |
| [0027](0027-cowries-sealed-spend-only-economy.md) | Cowries: a sealed, spend-only economy in `meet_econ`; gifts give status, never cash | Proposed | Owner decisions 2 and 5 (2026-11-25) | M2-PR1; counsel OD-44; owner OD-45, OD-46 |
| [0028](0028-play-billing-verification-rtdn-clawback.md) | Play Billing: verify on the server, listen to RTDN, claw back voids | Proposed | Owner decision 4 (2026-11-25) | Spike S-15; payments profile fixed and products created; OD-44, OD-51 |
| [0029](0029-rwanda-opens-on-launch-terms.md) | Rwanda opens on Nigeria's launch terms (direct payment, email and Google, English, RWF), disabled until the admins approve; supersedes ADR-0001's language condition for Rwanda only | Accepted (2026-12-01) | Owner, 2026-12-01 | Counsel on OD-54, OD-55; owner on OD-57 |
| [0030](0030-rwanda-gets-meet-on-nigerias-rollout.md) | Rwanda gets Meet on Nigeria's rollout: no RW `meet.v5` override; meet-ups stay open | Accepted (2026-12-01) | Owner, 2026-12-01 | Kinyarwanda moderation before general; RW legal-document rows for Meet |
| [0031](0031-meet-public-photos-auto-approved.md) | Meet for everyone: photos approved automatically (`meet.photos.auto_approve`, on in NG and RW), automatic safety holds (three reporters in 30 days, child-safety at once), readiness with no moderator; supersedes OD-41's human photo review | Accepted (2026-12-01) | Owner, 2026-12-01 | Legal pages live in NG and RW; the owner's readiness ticks and release SQL; a verification officer before photo verification |
| [0032](0032-english-only.md) | English only: Nigerian Pidgin (`pcm`) removed from the app, the websites (`/pcm` redirects to `/en`), the country rows, profiles and Ask Suskii; safety rules still read Pidgin; supersedes ADR-0001's and ADR-0016's bilingual requirement | Accepted (2026-12-01) | Owner, 2026-12-01 | A new ADR and a native-speaker review (OD-20) to bring Pidgin back |
| [0033](0033-owner-accepts-counsel-risk-for-meet.md) | The owner accepts the counsel risk on OD-37 (age assurance), OD-38 ("show me" in Nigeria) and OD-42 (child-safety route); defaults ship, readiness `counsel_od37_od38_od42` ticked on that basis | Accepted (2026-12-03) | Owner, 2026-12-03 | Counsel's answer, if it differs |
| [0034](0034-flutterwave-in-app-payments.md) | In-app payments through Flutterwave (test mode), 10% commission, the platform carries every gateway fee; Rwanda pays out to MTN MoMo, Airtel Money and banks; supersedes ADR-0025 per country once switched, ADR-0003's fee bearer, OD-06's 12.5% and OD-10 | Accepted (2026-12-05) | Owner, 2026-12-05 | Airtel code `MPS` to confirm; fixed-IP relay before live transfers; Play financial-features declaration |
| [0035](0035-meet-vip-revenuecat.md) | Meet VIP sold through Google Play Billing and Apple IAP, managed by RevenueCat; the server stores RevenueCat's own verdict (webhook re-reads the v2 API; app `sync`), VIP lifts the likes and winks allowances; supersedes ADR-0028 for the subscription only | Accepted (2026-12-06) | Owner, 2026-12-05 | RevenueCat project, store products and secrets; privacy notice line (OD-61) |
| [0036](0036-meet-subscription-tiers.md) | Meet tiers Premium, Gold (includes Premium) and VIP (add-on); one subscription row per RevenueCat entitlement; perks as configuration asked through `meet_has_perk`; USD base prices localised by the stores; supersedes ADR-0035 decision 2 | Accepted (2026-12-06) | Owner, 2026-12-06 | Store products at the USD prices; OD-64 safety choices; OD-65 |
| [0037](0037-meet-tier-perks.md) | Meet tier perks built as the safer versions: visitors with browse-privately and 30-day retention, Active today not Online, city counts not positions, read markers seen with VIP; boost, rewind, likes, requests, themes, badge, priority | Accepted (2026-12-06) | Owner, 2026-12-06 | DPIA row for profile visits; paid boosts need store consumables |
| [0038](0038-meet-explore.md) | Meet Explore: boosted spotlight, grid ordered VIP/Gold/Premium, tabs, Online presence and whole-km distance (supersedes D20, D21 for cards), basics, moods, Featured, Activity counts | Accepted (2026-12-06) | Owner, 2026-12-06 | DPIA update for presence + km; paid boosts |
| [0039](0039-fixed-egress-ip-for-flutterwave-transfers.md) | A fixed outbound IP for Flutterwave transfers: the Transfer API refuses non-whitelisted addresses **in test mode too** (observed 2026-12-07) and Edge Functions have none; recommended a Cloud Run relay behind Cloud NAT with a reserved address; supersedes ADR-0034's "test mode is not affected" | Accepted (2026-12-09, option 1) | Owner, 2026-12-09 | Applying it per environment (a spend, the owner's yes); until then no environment routes payouts to Flutterwave |
| [0040](0040-customer-service-charge.md) | A 5% customer service charge on top of the price (its own checkout line, never shown to the provider), separate from the provider's 10% commission; the platform bears every processing fee; the whole payment is held; payments become the payer's records; supersedes ADR-0034 on what the customer pays and OD-04's goods-money surcharge under platform-borne fees | Accepted (2026-12-08) | Owner, 2026-12-07 | OD-67 (the charge on refunds and cancellations); the `jobs` commission-column revoke once old apps age out |
| [0041](0041-payment-methods-per-country.md) | Each country pack names how its customers pay (Nigeria: card, bank transfer, USSD, never mobile money; Rwanda: MTN MoMo, Airtel Money, card); `start_payment` refuses anything else; a country cannot go live without a list | Accepted (2026-12-08) | Owner, 2026-12-08 | OD-66 (Rwanda bank transfer and USSD need a gateway that offers them) |
| [0042](0042-instant-withdrawals.md) | A withdrawal becomes a payout the moment it is approved (a trigger on `withdrawals`, any path), the worker is woken at once, a failed dispatch is retried every five minutes and never refuses; payouts go to the account the withdrawal names; young transfers are checked every minute; four-eyes thresholds unchanged; supersedes the hourly sweep | Accepted (2026-12-08) | Owner, 2026-12-08 | ADR-0039's fixed IP before Flutterwave transfers run |
| [0043](0043-doodle-wallpaper-holiday-hat-and-home-buttons.md) | The doodle wallpaper (Errands and Meet); the Christmas hat 1 Dec to 6 Jan on the in-app logo, the launcher icons (baked in: off with the first release after 6 January) and the websites; the Meet sticker banner; the lens-shaped Suskii AI and New request buttons, the AI button's four lines dissolving into each other. The owner's React components ported to Flutter, still under reduce motion and in tests | Accepted (2026-12-08) | Owner, 2026-12-08 | The assistant's prompt answering Meet questions; the January release that removes the icon hat |
| [0044](0044-app-renamed-suskii-errands-and-meet.md) | The app is renamed "Suskii : Errands & Meet" on the stores, the websites, emails, push and checkout; the launcher label is "Suskii : E&M"; "Suskii" alone stays in sentences; the payout narration is "Suskii payout"; package IDs, the domain and the legal pages unchanged; Play listing sent for review 2026-12-08 | Accepted (2026-12-08) | Owner, 2026-12-08 | Play's approval, then the website deploy; the Google sign-in consent screen's name (owner); counsel's legal pages |
| [0045](0045-meet-store-subscription-groups.md) | Meet store products: on iOS Premium and Gold share a subscription group (Gold ranked higher, so buying it upgrades in place) and VIP has its own, so it stacks; on Play the app asks the store to replace an active Premium when Gold is bought. Supersedes the "one group" line of ADR-0036 decision 6 | Accepted (2026-12-08) | Claude Code, from the owner's tiers (ADR-0036 decision 1) | Store products being created (RB-20) |
| [0046](0046-ask-suskii-v3-platform-knowledge.md) | Ask Suskii v3: answers about Errands and Meet only from 521 checked facts through a `search_help` tool (BM25, no model), and a card that opens any of 42 listed pages (`open_page:<key>`, held in the function, a CHECK and the app) | Accepted (2026-12-08) | Claude Code, from the owner's brief | v3 prompt through the eval suite (RB-11) before the store app sends `client_actions: 3` |

Decision refs D-01…D-10 come from [the Phase 0 checkpoint](../research/CHECKPOINT-PHASE-0.md#2-decisions-made). Open client decisions live in [docs/OPEN-DECISIONS.md](../OPEN-DECISIONS.md).
