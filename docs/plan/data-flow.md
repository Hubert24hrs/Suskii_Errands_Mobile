# Data-flow diagram and data classification

| | |
|---|---|
| Owner | Claude Code |
| Date | 2026-09-16 |
| Status | Phase 1 draft — feeds the DPIA (`docs/research/compliance-checklist-and-dpia.md` §4) |
| Inputs | [architecture-c4.md](architecture-c4.md) (trust boundaries), [erd.md](erd.md) (where data rests), [threat-model.md](threat-model.md) |

The spec asks for a data-flow diagram marking personal, biometric, criminal-record and financial data. This document adds location, which the threat model ranks third by harm, and government identifiers, which carry their own uniqueness constraints in the ERD.

## Data classes

| Tag | Class | Examples | Sensitivity | Rule |
|---|---|---|---|---|
| **P** | Personal | Name, phone, email, avatar, device ids, IP | Standard | Minimise; redact from logs, analytics and LLM prompts |
| **G** | Government identifier | NIN, BVN, Ghana Card, SA ID number, passport number; the first name, the surname and the birth date printed on a provider's ID, while `kyc.id_details` is on (ADR-0070) | High | Encrypted with blind index (ADR-0007), the name and the birth date without one. A number is never returned to clients after submission; the rest is in the person's own copy of their data (row 4) |
| **B** | Biometric | Selfie and liveness frames, face templates | **Special** | Explicit separate consent; **never stored by Suskii** — captured by the vendor SDK and held vendor-side; we keep job ids and outcomes only |
| **C** | Criminal record | Police-clearance documents and certificate numbers | **Special** | Explicit separate consent; upload-only bucket; officer access audited; **no free-text criminal-history notes anywhere** (spec) |
| **F** | Financial | Payment references, payout accounts, ledger, withdrawals | High | Card data never touches Suskii (hosted checkout); payout accounts encrypted with blind index |
| **L** | Location | Live pings, trip trails, saved places, access notes | High | Live pings never persisted; samples kept 90 days; access notes encrypted and revealed only during an active job |
| **M** | Content | Chat, voice notes, proof photos, AI transcripts | Medium–High | Job-scoped; moderated; AI transcripts stored redacted only |

## Trust boundaries

| # | Boundary | Inside | Crossing it requires |
|---|---|---|---|
| TB1 | **Device** | App, local store, vendor SDKs | TLS with pinning; integrity token for sensitive actions |
| TB2 | **Edge** | Cloudflare | WAF, rate limits, Turnstile |
| TB3 | **Supabase project** (EU) | Auth, API, Realtime, Storage, Edge Functions, Postgres | JWT; RLS; column grants |
| TB4 | **GCP project** (EU) | AI service, workers, BigQuery, Secret Manager | JWT verified against JWKS (ADR-0012); workload identity |
| TB5 | **Third-party processors** | Gateways, KYC vendor, LiveKit, SMS/telephony, push, maps, LLM, SOS partners, observability | DPA; minimum data; signed webhooks |
| TB6 | **Staff** | Admin dashboard users | Cloudflare Access, SSO, MFA (`aal2`), role scopes, audit |

## Level 0 — context flows

```mermaid
flowchart LR
    U(["Customer / Provider<br/>(TB1 device)"])
    S["Suskii backend<br/>(TB3 Supabase · TB4 GCP)"]
    STAFF(["Staff<br/>(TB6)"])
    TC(["Trusted contact<br/>(anonymous)"])

    GW["Payment gateways"]
    KYC["KYC vendor"]
    COMMS["LiveKit · SMS · telephony · push"]
    LLM["Vertex AI"]
    MAPS["Maps"]
    SOS["SOS partner"]
    OBS["Sentry · PostHog · BigQuery"]

    U -- "P L M F(refs)" --> S
    U -- "B G — SDK direct to vendor" --> KYC
    U -- "F(card) — hosted checkout direct to gateway" --> GW
    KYC -- "outcomes only" --> S
    GW -- "F(refs, fees) webhooks" --> S
    S -- "F(payout accounts)" --> GW
    S -- "P(phone) · M(push text) · audio" --> COMMS
    S -- "M(redacted)" --> LLM
    U -- "P(address search)" --> MAPS
    S -- "P L — active incident only" --> SOS
    S -- "pseudonymised · scrubbed" --> OBS
    STAFF -- "scoped reads, audited" --> S
    TC -- "L — token, active trip only" --> S
```

Two design choices in this diagram do most of the privacy work:

1. **Biometric data goes from the device straight to the KYC vendor.** It never crosses TB3. Suskii receives only job ids, outcomes and reason keys.
2. **Card data goes from the device straight to the gateway's hosted checkout.** It never crosses TB3, which keeps PCI scope to SAQ-A.

## Level 1 — flows in detail

| # | Flow | From → To | Classes | Protection in transit | Rests at | Retention |
|---|---|---|---|---|---|---|
| 1 | Sign-in OTP (**removed 2026-12-20**, #258; this path will carry OD-79's confirmation code once an SMS company is contracted) | App → Auth → SMS hook → SMS vendor → phone | P | TLS; hook signed (Standard Webhooks) | `auth.users` | Life of account |
| 2 | Customer facial verification | App (vendor SDK) → KYC vendor | **B**, G | Vendor SDK TLS | **Vendor only** | Vendor contract; deletion on closure |
| 3 | Verification outcome | KYC vendor → webhook Edge Function → `kyc.verification_sessions` | outcome, reason key | Signed webhook | `kyc` schema | Life of account + 5 years |
| 4 | Government ID submission | App → `submit_identity` (installed apps: `submit_identity_document`) → `kyc.identity_documents`; the kind, the country and the name and birth date of the form, without the number, in the person's data export | **G** | TLS pinned; encrypted at rest with blind index | `kyc` schema | Life of account + 5 years |
| 5 | Police clearance upload | App → signed upload URL → `kyc-docs` bucket; metadata → `kyc.police_clearances` | **C**, G | Signed URL, write-only | `kyc-docs` bucket | 5 years after closure |
| 6 | Officer review | Staff → `get_kyc_step_payload` (what was typed) and the `kyc-document-url` function → a link that works for 60 seconds → browser, where an ID leaves the screen after 60 seconds | **C**, B-derived, G | TB6 controls; every view writes `audit.kyc_access`, before anything is handed out | Not copied | — |
| 7 | Request creation | App → `requests` (+ media to `request-media`; + somebody else at the place, when the customer names one, to `request_business_details`: a name and a phone number, which the provider reads once the errand is paid for and theirs, ADR-0074) | P, L, M | TLS pinned | `public` | Financial record rules once paid; the person at the place until 90 days after the errand has ended (`requests.onsite_contact_retention_days`), or until the customer's account goes |
| 8 | Access note | App → `set_request_access_note` (text, or copied from a saved place) → `private.request_access_notes`; revealed to the assigned provider via `reveal_access_note` while en_route, arrived or in_progress | **L** | Sealed at rest (ADR-0018); function-gated; every provider read is a `job_events` row | `private` (ciphertext); saved places' notes in `public.saved_places`, ciphertext granted to nobody | Request note deleted when the job leaves the working window (completion, cancellation, expiry, dispute); a saved place's note until the user deletes it or the account is erased |
| 9 | Offers and negotiation | App ↔ RPC; realtime per-thread channels | F (amounts), M | Private channels | `public` | 7 years (financial) |
| 10 | Card payment | App → gateway hosted checkout | **F (PAN)** | Gateway TLS; **never Suskii** | Gateway | Gateway |
| 11 | Payment confirmation | Gateway → webhook Edge Function → `webhook_events`, `payments`, ledger | F (refs, fees) | Signature + server verify | `public`, `ledger` | 7 years |
| 12 | Live tracking | Provider app → Realtime Broadcast → customer app | **L** | Private job channel | **Not persisted** | — |
| 13 | Trip trail | Provider app → `record_location_sample` → `location_samples` | **L** | TLS pinned | Partitioned table | 90 days (dispute hold copies out) |
| 14 | Trip share | Trusted contact → `get_shared_trip(token)` | **L** | Hashed expiring token | — | Link expiry |
| 15 | Chat | App → `send_message` (moderation first) → `messages`; images → `chat-media` | M, P | TLS pinned; private channel | Partitioned table | 12 months |
| 16 | In-app call | App ↔ LiveKit Cloud (room token from Edge Function) | audio | DTLS-SRTP; **no recording** | Metadata only in `calls` | 12 months |
| 17 | PSTN fallback | Edge Function → telephony vendor → both phones | P (phone numbers) | Proxy numbers | Vendor call records | Vendor contract |
| 18 | Push notification | Worker → FCM/APNs → device | P, M | Vendor TLS | Google/Apple transit | — |
| 19 | AI concierge (text) | App → AI service → Vertex Gemini | M (**redacted**), P minimised | JWT (ADR-0012); TLS | `ai_messages` redacted | 90 days |
| 20 | AI concierge (voice) | App → LiveKit → voice agent → Gemini Live | audio, M | DTLS-SRTP; TLS | Redacted transcript only | 90 days |
| 21 | Address search | App → Google Places | P, L (query text) | Vendor TLS | Google | Google terms |
| 22 | Payout | Worker → gateway transfer API | **F** (payout account) | TLS; secrets in Secret Manager | Gateway | 7 years (ledger) |
| 23 | SOS | App → `raise_sos` → Edge Function → partner API; ops console | P, **L** | Signed partner API | `sos_incidents` | Incident record retention |
| 24 | Analytics export | Postgres → BigQuery | pseudonymised | Scheduled job; EU dataset | BigQuery | Per table |
| 25 | Product analytics | App → PostHog (EU) | event names, pseudonymous id | TLS | PostHog | Vendor contract |
| 26 | Crash reports | App / services → Sentry | stack traces, **scrubbed** | TLS | Sentry | Vendor contract |
| 27 | Contact number (OD-79, 2026-12-21) | App or website → `set_contact_phone` → `private.contact_phones`; opened only for the person (masked), for the SOS desk through `sos_contact_phone` and for support through `staff_job_contact` on a paid job that has stopped moving (both audited before they answer), and in the person's data export | P | TLS pinned; sealed at rest (ADR-0018) with a non-unique blind index | `private` schema | Life of account; deleted on erasure |
| 28 | Meet photo check (ADR-0065, 2026-12-22) | `meet-media-worker` → Google Cloud Vision (SafeSearch) | M (a profile photo or photo status and its small copy, hidden data removed; no name, id or path) | TLS; a token for this one service | Google: in memory only [V]. The five levels stay on the photo's row, which no API role can read; the audit row of an automatic approval says only that the check found nothing | Google: not kept [V]. The levels: as long as the photo's row |
| 29 | Where new accounts come from (ADR-0074, 2026-12-31) | App or website → `set_first_country` → `private.first_country_counts` | The country the phone is in, and nothing else about it | TLS pinned | A number for each day, country of the phone and chosen country, with no account beside it. For seven days `private.idempotency_keys` holds that an account has been counted, not as what | Kept: numbers, with no account beside them |
| 30 | Email about an ID that was approved or refused (ADR-0079, 2027-01-01), when no alert reached a phone | `notifications-worker` → Resend → the person's mailbox | P (the email address, and which of the two it was; no name, no kind of ID, no number, no reason) | TLS | Resend, and the mailbox. With us only that it went out or why not (`notification_deliveries`) | Resend: vendor contract. The row names the account by its internal number, never the address, and no period is set for it |
| 31 | Tag along in Meet (ADR-0071, 2026-12-31, switched off) | App → `meet_create_tag_along`, `meet_ask_tag_along` → `meet_tag_alongs`, `meet_tag_along_requests`; read only through functions. The place and the times reach the author and the one person they said yes to; everybody else in Meet who takes part reads the city, whole kilometres to an area, the day and the part of the day | **L** (a place and a time somebody will be there), M (a note) | TLS pinned | `public`, readable by no API role. When it is reported a copy without the point on the map goes to `meet_report_evidence`, for the moderators | 30 days after it is over, longer while a case about it is open; with the profile when that is deleted |

## Rules the flows impose on the build

| Rule | Flows | Owner |
|---|---|---|
| **Push payloads carry no message bodies, addresses or amounts** — only a notification id; the app fetches content after unlocking | 18 | Kimi Code + Claude Code |
| **KYC captures are never cached on the device** after upload | 2, 4, 5 | Kimi Code |
| **Nothing in flows 2, 4, 5, 22 appears in Sentry, PostHog or logs** — scrubbing rules tested, not assumed | 25, 26 | Both |
| **Redaction runs before every LLM call**, and the redacted form is what gets stored | 19, 20 | Claude Code |
| **Address search queries are not logged by Suskii** | 21 | Both |
| **The contact number reaches nobody but the person, the SOS desk, and support while a paid errand of theirs has stopped moving or its payment is disputed at the bank** (`staff_job_contact`, 2026-12-22): not providers, customers or Meet members, and not push payloads, audit rows, logs, analytics or the concierge. Every look leaves an audit row | 23, 27 | Claude Code |
| **Live location is never written by the tracking path** — only the sampled RPC persists points | 12, 13 | Both |
| **Staff reads leave an audit row** for classes B, C, G and L | 6, 23 | Claude Code |

The first rule is a UI change for Kimi: push payloads transit Google and Apple, so a message preview in a notification leaks conversation content to a third party. Logged in the draft review and `HANDOFF.md`.

## Cross-border transfers

Hosting is in the EU; users are in Africa. Every row below is a transfer the DPIA must give a lawful basis for, per country (OD-15, compliance checklist D7).

| Processor | Data classes | Processing location | Status |
|---|---|---|---|
| Supabase | all classes at rest | EU (London provisional) | ADR-0008, pending S-01 |
| Google Cloud (Cloud Run, BigQuery, Vertex AI) | M, P, pseudonymised analytics | EU (`europe-west2`) | Vertex regional availability unverified — S-07 blocked on billing [A] |
| Google Cloud Vision | M (Meet photos) | Called at Google's EU address. Google's page promises EU-only processing for text detection, not for this check [V] | Cloud Data Processing Addendum [V]; ADR-0065 |
| Smile ID | **B**, G | Vendor-stated locations | **Unverified [A]** — contract question (vendor matrix §4) |
| Flutterwave / Paystack | F | Per country and vendor | Unverified [A] — merchant agreement |
| LiveKit Cloud | audio (transient) | Region-pinned where possible | Unverified [A] |
| Termii / Africa's Talking / Infobip | P (phone numbers) | Vendor locations | Unverified [A] |
| FCM / APNs | P, M (minimised by the push rule above) | Google / Apple global | Standard terms |
| Resend | P (the email address; the codes of Supabase Auth, and that an ID was approved or refused) | Vendor locations | Unverified [A] |
| Google Maps Platform | P, L (queries) | Google global | Standard terms |
| AURA / Rescue.co / NG partner | P, L | In country | Contract pending |
| Sentry, PostHog | scrubbed / pseudonymous | EU hosting options | Choose EU regions at setup |

6 rows above carry an `[A]`. Each becomes a contract or spike question before its data class flows in production, and each is tracked in the compliance checklist D6 (processor DPAs).
