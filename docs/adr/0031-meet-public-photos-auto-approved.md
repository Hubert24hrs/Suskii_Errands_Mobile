# ADR-0031: Meet for everyone: photos approved automatically, automatic safety holds

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-01 |
| Deciders | Owner, for the client; Claude Code |
| Supersedes | OD-41's "every photo is human-approved" and its staffing rule (ADR-0026 D3 and the staffing half of D25, design §8.3 "Staffing"). ADR-0026 otherwise stands |
| Related | ADR-0026 (D3, D13, D16, D23, D25), ADR-0030, OD-25, OD-41, OD-49, RB-17, migration `20261202120000_meet_public_auto_approve`, pgTAP 92 |

## Context

OD-41 (decided 2026-11-26) made a person approve every Meet photo before anyone else could see it,
and the readiness guard (D23) refused to take `meet.v5` beyond testers until two `meet_moderator`
accounts with a verified second factor existed. On 2026-12-01 the live backend (the testers'
sandbox) has no admin accounts at all, so no photo would ever be approved and nobody would ever
appear in Discover.

The owner was told this and the trade-offs, and decided on 2026-12-01:

1. "I want the photos to be auto approved (no admin required)."
2. "Meet to be public for everyone (don't make it limited to testers, everyone should access it)",
   in Nigeria and Rwanda.
3. "Do everything for me": the child-safety page, the Meet guidelines page and what Google Play
   requires for a dating or social app.

## Decision

**Photos.** A configuration key, `meet.photos.auto_approve` (remote config the apps may read but never act on, a country
row over the global one), decides who approves an ingested photo:

- On (Nigeria and Rwanda): once the media worker has stripped the metadata and made the thumbnail,
  the photo is `approved` at once. It is recorded as the system's decision: `review_source = 'auto'`,
  no reviewer, an `audit.log` row (`meet.photo.auto_approve`) and no moderation case. A photo
  status goes `live` the same way.
- Off (the global default, so any other country): exactly the OD-41 flow, a `pending_review` photo
  behind a case a person decides. Switching back needs no release.
- Text keeps its rules everywhere. The contact filter still blocks before delivery (OD-40), and a
  held first name, bio, prompt or status caption still waits for a person. A photo status whose
  caption was held waits with it.
- Photos already waiting when the migration runs are approved the same way, and their photo-only
  cases close as superseded, telling nobody.
- **Photo verification (the blue tick) is unchanged.** It still needs a person: a tick granted by
  nobody would mean nothing. Only photo statuses wait on it (D13, binding), so photo statuses are
  unavailable until a verification officer exists, and `meet.photo_verification` should stay off
  until then so that nobody submits a selfie no one will review.

**Automatic holds replace the first line of human moderation.**

- A member report for `underage` or `child_safety` holds its subject at once, as OD-49 already did.
- New: when `distinct_reporters` (3) different members report the same person within `window_days`
  (30), with dismissed reports not counted, the person is held (`hold_reason = 'report_threshold'`).
  `meet.reports.auto_hold` holds the numbers, clamped to at least two reporters so one person can
  never hide another alone.
- A hold of any kind hides the person from discovery, likes, matches, chat and statuses, and their
  photos from everybody but themselves, through `private.meet_reachable`.
- The held person is not told, and their own `held` flag does not move (D25: a visible hold is a
  report oracle). Nobody else is notified either.
- Holds are sticky. They lift only when a person resolves every report that holds them
  (`admin_meet_resolve_report`); a reporter leaving, or a new profile, does not lift one.

**Readiness.** The guard (D23) stays. `meet_moderators_staffed` is now answered by two moderators
with a verified factor *or* automatic approval in every launch country (live countries plus NG and
RW). A new automatic item, `meet_auto_holds_configured`, checks the hold rule. `csae_page_live` and
`meet_guidelines_page_live` become automatic: a published `child_safety` and current
`meet_guidelines` legal-documents row with a real https address in every launch country. The other
m1 items are the owner's to tick. The migration does not switch `meet.v5` on; the owner runs the
release SQL in the PR once the pages are live.

## Consequences

- **No person sees a photo before the public does.** There is no image-moderation or CSAM
  hash-matching vendor, so an explicit photo, a photo of a child or somebody else's photo goes live
  and stays live until members report it. The controls left are the 18+ gate (OD-37), member
  reports, the automatic holds, exact-copy detection (`meet_photo_reuse`) and the photo-only
  storage reads. This is the risk the owner accepted. [A] Whether Google Play's dating-app reviewers
  accept user reporting alone as the moderation for photos is not known; Play's published policy
  asks for in-app reporting and a way to act on reports, both of which exist.
- **Nothing acts on a report except a hold, until someone does.** Reports, cases and evidence keep
  accumulating, and `meet_moderation_sla` will go to warn and then fail as they age. That is the
  correct signal: the moment the owner adds a `meet_moderator` or super admin, RB-17's queues are
  waiting with everything in order.
- **Child-safety obligations still need people.** RB-17 section 4 (preserve, ban, report through
  the counsel-confirmed route, OD-42) still needs a super admin to carry out a ban and the
  escalation. A child-safety report hides its subject at once, so the harm is contained while that
  waits; the contact address on the child-safety page is what Play requires to be monitored.
- Kinyarwanda text passes the automated checks (ADR-0030 Consequences), so in Rwanda reports are the
  only line for text as well as photos.
- Turning `meet.photos.auto_approve` off for a country restores OD-41 there with no release, and
  the readiness item then needs two moderators again for any widening of the rollout.
