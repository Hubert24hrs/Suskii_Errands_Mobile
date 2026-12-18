# ADR-0053: Payment webhooks are stored minimised, not raw

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-18 |
| Deciders | Owner (security pass of 2026-12-18: keep no card or customer data the platform does not use); Claude Code for the design |
| Supersedes | Nothing in full. **Amends** ADR-0034 decision 3 ("a webhook is verified by hash, stored raw, …") and the CLAUDE.md non-negotiable "verify signature, store raw, de-duplicate, then verify server-side": the event is now stored minimised. Every other step of both stands |
| Related | ADR-0028 and ADR-0035 (the same pipeline for store and RevenueCat events), ADR-0007 (field encryption), threat model row R "dispute over whether money moved", RB-02, RB-03, OD-73 |

## Context

`payments-webhook` stored every Flutterwave event body whole in `webhook_events.payload`, and
stored events whose signature it refused as well (`signature_valid = false`). A Flutterwave charge
event carries the customer's name, email and phone number, card fragments (the first six and last
four digits), the payer's IP address and a device fingerprint [S: staging rows, 2026-12-18 audit].
None of it is read again: `ingest_webhook` writes the row, the worker reads only the gateway, event
id, signature flag, attempts and processed time, and confirmation never trusts the body — it asks
Flutterwave for the transaction by id (`verifyCharge` / `verifyTransfer` in the payment provider,
ADR-0034 decision 3). The body was kept as evidence, not as input.

Kept whole, it is a copy of personal and card-adjacent data in the one table every backup carries,
with no retention rule (partitions are created and never dropped), and refused events let anybody
who can reach the URL write into it.

## Decision

1. **A verified event is stored as the fields the platform uses**: the event type, the gateway's
   transaction id and references (`tx_ref`, `flw_ref`, `reference`), status, amount, currency and
   fees, plus `_raw_sha256`, the SHA-256 of the exact body received. Nothing else is written.
2. **A refused signature is not stored.** It is counted instead, per gateway per quarter hour, in
   `private.webhook_rejections` through `public.gateway_note_invalid_webhook` (service role only,
   called best-effort so a counting failure never changes the 401). The count is what an alert
   needs; the bodies were attacker-chosen and never useful. **The database holds the same line**:
   `private.ingest_webhook` counts a refused signature and returns without storing it or queuing
   an outbox event, and minimises a Flutterwave body that arrives whole. A receiver deployed
   before this change (the sandbox, until its functions are redeployed) therefore can neither
   store a refusal nor put back what decision 3 removes.
3. **Rows already stored are rewritten the same way** by `20261218160200`, with `_stored_sha256`
   (the hash of the JSON that was stored, since the raw body no longer exists) and
   `_minimised = 'ADR-0053'` so the rewrite is visible and runs once.
4. **Retention is a setting with no default.** `private.drop_expired_webhook_partitions()` runs
   daily and does nothing until `webhook_events.retention_months` is set in remote config. With a
   period set, a month's partition is dropped once the whole month is older than the period and
   every verified event in it has been processed. The period is counsel's decision (OD-73): as long
   as financial records must be kept if these are payment records, about thirteen months if the
   ledger is the record.
5. RevenueCat events are unchanged: their receiver has always dropped `subscriber_attributes`, the
   only place an email or name appears, and what remains is opaque ids, products and prices.

## Consequences

- The repudiation control in the threat model no longer rests on a stored body. It rests on the
  ledger, the gateway's references on every payment, the hash of what was received, and
  Flutterwave's own record of the transaction, which `verifyCharge` reads on demand. If the
  gateway resends an event, the hash proves whether it is the body that was received.
- Debugging an event can no longer start from the stored body; it starts from the gateway's own
  copy of the transaction, which `verifyCharge` and `verifyTransfer` return.
- A flood of forged events costs one counter row per quarter hour instead of a row each.
- Until counsel answers OD-73, nothing is deleted: the change removes data from rows, not rows.
