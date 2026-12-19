# ADR-0058: Dispute evidence: each side files its own, only the deciding staff see both

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-19 |
| Deciders | The owner (2026-12-19): the request, that evidence is seen by the admin only, and that Claude builds the screens. Claude Code: everything else here. Retention is an assumption until counsel answers OD-76 |
| Supersedes | Nothing. Restates `submit_dispute_evidence` (from `20261218160000`), `resolve_dispute` (from `20261218190000`), `my_pending_balance` (from `20261012130200`), `get_job_earnings` (from `20261208120100`), `get_money_alarm` (from `20261219130000`, ADR-0057) and the `dispute_evidence_read` policy (from `20260922120700`) whole |
| Related | ADR-0054 (finding of fault and the service charge), ADR-0055 (chargebacks), ADR-0056 and ADR-0057 (the money alarm), RB-02, RB-01, OD-76, `20261219150000`–`20261219150400`, tests 33, 130, 131, 132 |

## Context

The owner asked, on 2026-12-19, that an admin be able to resolve disputes from the dispute section:
the customer shows with a photo that the job was not done, the provider shows with a photo that it
was, other measures help settle it, and the admin decides who is right and refunds the customer,
pays the provider, or pays part when the work is half done.

Most of the money side existed: `resolve_dispute` could refund all, none or part of a held payment,
with ADR-0054's finding of fault deciding the service charge. What did not exist was everything
around the decision:

- **Evidence.** `submit_dispute_evidence` took a path into the job's own folders (`job-proofs`,
  `request-media`), which only the provider can write to; the customer had nowhere to put a photo.
  No app had a screen for it, and the sheet that opens a dispute promises one.
- **Visibility.** Asked whether each side should see the other's evidence, the owner answered
  "No, only the admin sees both". `dispute_evidence` already showed a party only their own rows,
  but let any officer or support agent in scope read the rest, including one who was on the job.
- **The officer's note.** `resolve_dispute(p_note)` wrote `disputes.resolution_note`, and
  `disputes` is granted to `authenticated` table-wide (`GRANT SELECT ON public.disputes TO
  authenticated`, `20260921121400` line 55) with both parties admitted by its policy. So every note
  an officer wrote for the file was readable by both parties, column for column.
- **The job row after a partial decision.** The ledger posted what was kept, but `jobs.net_minor`
  and `commission_minor` kept their pre-dispute values. On staging (dispute c143b2d3, 2026-12-19) a
  5,000.00 job half refunded with no finding showed the provider 4,500.00 net, with 2,250.00
  actually posted; the payout sweep, the home screen, job earnings and the pending balance all read
  the row. The CHECK `jobs_net_is_amount_less_commission` made the row impossible to correct.
- **Nothing watched the SLA.** ADR-0056's stalled-jobs check leaves `disputed` jobs out because a
  dispute has a 72-hour SLA of its own, and nothing alarmed when it passed.

## Decision

**A private bucket per dispute, a folder per person.** `dispute-evidence`, object names
`<dispute_id>/<uid>/<client_uuid>.<ext>`, JPEG, PNG or WebP up to 10 MiB. HEIC is refused because
the app's metadata stripper (`image_metadata.dart`) reads those three containers only, so a HEIC
would arrive with the place it was taken. A party uploads into their own folder while the
dispute is open or under review and their side's window is open, while their side has filed
fewer than `dispute.evidence_max_files` (10) photos, the number the screens show as slots left; an
upload that was never filed takes no slot, and a person holds at most twice the limit in objects
so retries cannot fill the bucket. A party reads their own folder only; a dispute
officer in scope who was not on the job, or a super admin, reads both. No client update or delete:
evidence that can be swapped after the other side has answered it is not evidence. The apps strip
EXIF before upload (`apps/mobile/lib/app/image_metadata.dart`).

**The table follows the files.** `dispute_evidence`'s staff branch is now the bucket's own rule,
`dispute_officer_may_read`: a dispute officer in scope, or a super admin, who was not on the job.
Support agents lose the row read they had, because a support agent is not the admin who decides. A party learns how many items the other side filed (`get_my_dispute`'s
`other_side_evidence_count`) and that something was added (a notice with no content), never what.

**A window per side.** `dispute.evidence_hours` (48, bounded 1 to 168) from the opening, with a
reminder when a side has filed nothing and has a day left. After the window nothing is filed or
uploaded, unless an officer asks that side for more (`request_dispute_info`), which reopens that
side alone for `dispute.info_request_hours` (24), notifies them, and is audited without its message.
The 72-hour SLA is unchanged.

**Filing checks the file.** `submit_dispute_evidence` keeps its signature. A party's photo or
receipt must be an uploaded object in their own folder (`ERR_EVIDENCE_NOT_UPLOADED` otherwise), the
window must be open (`ERR_EVIDENCE_WINDOW_CLOSED`), and a side files at most the file cap and five
times that in items (`ERR_EVIDENCE_LIMIT_REACHED`). The idempotency key is
`dispute.evidence:<dispute_id>:<client_uuid>`. An upload that answers "already exists" counts as
uploaded, and filing the same path again returns the same evidence id, so a retry after a lost
response never makes a second item. Staff keep their existing right to file a job's own photos.

**Two texts on a decision.** `resolve_dispute` gains `p_party_reason` (optional), which is what the
parties read in `disputes.resolution_note`; `p_note` stays required and is the officer's own, kept in
`dispute_notes`, which only officers in scope read. A new column on `disputes` would not do: the
table-level grant makes any column added to `disputes` readable by both parties, which is the leak
this replaces. Every note written before this migration was typed as the officer's own, so the
migration moves each one into `dispute_notes` (author the officer who posted the decision, from the
ledger, else NULL; time the resolution) and sets `resolution_note` to NULL, and the apps show a
stock sentence for the decision instead. Asserted in test 131.

**The parties' reads.** `my_disputes` and `get_my_dispute` return the case from the caller's side:
role (a worker counts as the provider), deadlines, what they may still do, their own evidence, the
other side's count, the requests made of them, and the outcome. The outcome carries the decision,
the party reason, the finding and the refund on the job; the customer also gets the service charge
returned and the total returned, the provider gets what they received, and neither gets the
other's keys. Every amount is read from the ledger posting, not recomputed.

**The officer's desk.** `dispute_case_facts` puts what the platform recorded in one place: the
job's timeline and lateness, proof photos with their distance from the address, the location
trail's closest honest approach (mocked samples counted, never used), chat and call counts, the
goods money, evidence counts, windows, requests and staff notes. `dispute_evidence_list` gives each
item with the bucket to sign it from; `dispute_party_history` gives each side's record in counts.
Each read is written to the audit log first. None of them decides anything: the officer does.

**The job row tells the truth.** `jobs.dispute_adjustment_minor` records what a decision took off
the price, in the job's own terms, and the CHECK becomes `net = agreed - coalesce(adjustment, 0) -
commission`. A refund decided on a dispute sets the three to what the ledger posted (a full refund
leaves 0 and 0); a release or rejection leaves the row alone. The migration repairs rows already
decided, but only where the arithmetic agrees with the ledger's own posting; anything else is left
and warned about, for a person. `my_pending_balance` stops counting a job whose decision already
posted the provider's share, which `available_minor` counts instead.

**The SLA alarms.** `get_money_alarm` gains `checks.overdue_disputes`: a dispute still open or under
review `ops.overdue_dispute_hours` (1; 0 turns it off) past the later of its SLA and either window.
Same shape as the other two checks, counts only.

**Retention.** Evidence rows, information requests and the folder are erased
`dispute.evidence_retention_days` (180, bounded 30 to 3650) after the dispute ends; the dispute,
the reason given, the officer's note and the ledger stay with the financial records. Erasing an
account does not erase the evidence sooner, because the folder is the dispute's. Both are
assumptions for counsel (OD-76). The bucket is **not** in the nightly Storage backup: the mirror
keeps an object deleted at the source for 120 days, which the purge cannot reach, so backing it up
waits on counsel too. A restore therefore brings back evidence rows without their files.

## Consequences

- The parties' apps need four screens: the case list, the case, adding evidence, and the outcome.
  The admin console needs evidence, facts, history, request-for-information and a resolve form
  with both texts. The owner decided Claude builds them, in a separate change; the plan is in
  `HANDOFF.md` (2026-12-19).
- A client older than those screens files nothing, so the narrower path rule breaks nothing in use.
- `get_job_earnings` has a new trailing column; `my_pending_balance` returns less for a provider
  with a decided dispute and `available_minor` the same amount more.
- The money alarm pages for an overdue dispute only once the `health` function and Terraform carry
  the scope (RB-14), as with ADR-0056 and ADR-0057.
- The privacy notice does not yet name dispute evidence, its viewers or its retention; that is for
  counsel with OD-76.

## Alternatives considered

- **Show each side the other's evidence.** The usual marketplace choice, and refused by the owner:
  a photo of somebody's home is not the other party's to keep, and evidence the other side can see
  invites evidence made to answer it.
- **Put the officer's note in a staff-only column of `disputes`.** Impossible without replacing the
  table-level grant with a column list, which would change every existing client's read of
  `disputes` at once. A separate table is additive.
- **Recompute the job row on read.** Every reader (the payout sweep, the home screen, the earnings
  views, the referral tracker, the finance summary) would need the same arithmetic, and one that
  forgot would pay the wrong amount. Correcting the row once, where the decision is made, is one
  place to get it right.
