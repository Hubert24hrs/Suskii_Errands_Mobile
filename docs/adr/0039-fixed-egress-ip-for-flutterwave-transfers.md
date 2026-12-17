# ADR-0039: A fixed outbound IP for Flutterwave transfers

| | |
|---|---|
| Status | Accepted, 2026-12-09 (owner: "i want flutterwave to be able to make payout"); option 1 |
| Date | 2026-12-07 |
| Deciders | Owner, for the client (spending, and where the relay runs) |
| Supersedes | ADR-0034's consequence "Test mode is not affected" (it is) |
| Related | ADR-0034 (Flutterwave), ADR-0023 (Cloudflare hosting), RB-04, `docs/research/flutterwave-api.md` §7, `infra/terraform` |

## Context

On 2026-12-07 the staging errand ran end to end with Flutterwave in **test mode**. The charge,
the signed `charge.completed` webhook and the hold all worked. The provider's withdrawal did not:
every `POST /v3/transfers` came back HTTP 400. The adapter used to discard Flutterwave's message,
so the cause was invisible. With the message reduced to a reason key (`failureReason`,
`_shared/payments/flutterwave.ts`), it read `gateway_ip_not_allowed`. Flutterwave refuses Transfer
API calls from addresses that are not on the merchant's IP whitelist, **in test mode as well as
live** [V, observed 2026-12-07]. ADR-0034 had assumed test mode was exempt.

Supabase Edge Functions, where `payments-worker` makes the call, have no fixed outbound address
[S], so there is nothing stable to whitelist. Checkout creation and charge verification worked
from the same functions, so only the transfer calls are known to be affected. Whether name
enquiry (`/accounts/resolve`) and the bank list need the whitelist too has not been observed from
a function.

Until this is solved, no Flutterwave payout can run in any environment. On staging, Nigeria
collects through Flutterwave and pays out through the console provider for now, so the rest of the
money path stays testable.

## Options

1. **A relay on GCP with a reserved address (recommended).** A small Cloud Run service in each
   environment's GCP project, sending its outbound traffic through Cloud NAT with one reserved
   static IP. `payments-worker` calls the relay instead of `api.flutterwave.com` for transfer calls
   only. The relay forwards a fixed allowlist of paths (`POST /v3/transfers`,
   `GET /v3/transfers/{id}`, and `POST /v3/accounts/resolve` if that turns out to need it). It
   refuses any caller without the worker's shared secret, and it logs no bodies or headers.
   The Flutterwave key stays in Supabase secrets and travels per request over TLS. That keeps
   one home for the key, and rotation stays a single step. GCP billing is active and the projects
   are Terraform-managed (2026-10-24), so this is a Terraform module and a container.
   Cost: a reserved IP and a NAT gateway per environment, a few US dollars a month each [A]. Check
   the GCP pricing page before applying.
2. **A small VM with a static IP** (any provider). Cheaper to reason about, but it is a server to
   patch and watch, and it sits outside the Terraform and deploy pipelines that exist.
3. **A third-party static-IP proxy service.** Fastest to switch on, but a new vendor would see the
   Flutterwave key in transit, which the owner's security brief argues against.
4. **Move payouts out of Edge Functions entirely** into a Cloud Run worker that has the static
   address. The cleanest end state, but it moves the whole payout path for one header's worth of
   problem.

## Decision

**Option 1, accepted by the owner on 2026-12-09**, after the Rwandan test-mode run paid in through
Flutterwave and had its payout refused with `gateway_ip_not_allowed`. Built the same day:
`services/flw-relay` (Node, no dependencies; forwards `POST /v3/transfers`, `GET /v3/transfers/{id}`
and `POST /v3/accounts/resolve` only, refuses callers without `x-relay-secret`, logs no bodies or
headers), `modules/environment` (network `egress`, Cloud NAT with one reserved address, the relay on
Cloud Run with Direct VPC egress, all created only when `flw_relay_image` is set), the
`services-flw-relay` workflow (tests, then a pushed image and its digest on demand) and
`FLW_RELAY_URL` + `FLW_RELAY_SECRET` in the adapter (only the whitelisted calls go through the relay).
Applying it is a spend and waits for the owner's yes per environment.

Earlier text, kept: Pending the owner. The recommendation is option 1, staging first, with the whitelisted address
recorded in RB-04. Production gets its own address and its own Flutterwave whitelist entry when
live mode is authorised.

## Consequences

- Nothing in production may route payouts to Flutterwave (`payout_providers`) before the relay
  exists. A withdrawal would be approved, fail on every attempt, and end in the stuck-event
  count. RB-04 says how to return the money when that happens.
- `gateway_ip_not_allowed` is now a reason an operator can see in `private.outbox.last_error`, and
  `payouts.failure_reason_key` carries it when a payout is failed by hand.

## Note, 2026-12-17: refunds go through the relay too

`POST /v3/transactions/{id}/refund` takes money out of the balance as a transfer does, and the
adapter sent it straight from the Edge Function, so a refund would meet the same IP refusal a
transfer did. It is now on both allowlists: `needsRelay` in
`supabase/functions/_shared/payments/flutterwave.ts` and `allowed()` in `services/flw-relay`, which
accepts only a numeric transaction id. Whether Flutterwave checks refunds against the IP whitelist
is not stated in its docs [A]; sending them through the fixed address is right either way. **The
relay image must be rebuilt and redeployed** (`services-flw-relay`, then `FLW_RELAY_IMAGE` in
infra-deploy) before a refund from staging can go through it; until then the relay answers
`relay_path_not_allowed` and the refund is retried, never recorded as failed.

**Correction, 2026-12-17.** The note above says the relay is redeployed with `FLW_RELAY_IMAGE` in
infra-deploy. That only applies when the relay is first created: the shared Cloud Run module
ignores image changes, so on an existing relay the plan shows no change. The image is rolled out
with `gcloud run services update flw-relay --image <digest>` (RB-04, "Updating the relay later").
Staging runs the refund-capable image since 2026-12-17, and the one refund that had failed on the
old image was re-issued and settled.
