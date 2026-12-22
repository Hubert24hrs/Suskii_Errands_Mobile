# ADR-0067: An incoming call rings through the job-alert channel and leaves the server at once

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-22 |
| Deciders | Claude Code, on the owner's instruction of 2026-12-22 that everything works on launch day in Nigeria and Rwanda |
| Supersedes | Nothing. Extends [ADR-0059](0059-job-alerts-ring-for-every-provider-a-job-reaches.md), whose decision 2 let only `request_matched` ring |
| Related | ADR-0022, PRD SH-15 to SH-17, `20260921120500_calls.sql`, `20261219160000_job_alert_push.sql`, `20261222150000_calls_ring_and_offers_name_the_errand.sql`, tests 25, 62, 135 and 170 |

## Context

A call between the two people on an errand could not be answered in practice:

- The alert waited for `notifications-dispatch`, which runs once a minute, so it left up to a minute
  after the call began.
- The call was given up after 45 seconds, often before the alert had left.
- The alert was an ordinary push: normal priority, no sound of its own, and the generic words "You
  have a new update".
- Nothing in either client listens to the realtime message `call.incoming`, so the push is the only
  way to learn of a call.

## Decision

1. **`private.notification_alert` answers `'job'` for `call_incoming` too.** The call then uses the
   channel, the sound and the high priority ADR-0059 built for new jobs. A channel of its own would
   need a new app on every phone; this one works on every phone that has 1.6.0.
2. **`start_call` starts the sender itself**, in the same way `notifications-dispatch` does. The
   minute's run stays as the second chance. A second run at the same moment sends nothing twice:
   `private.claim_outbox` skips what another run holds.
3. **The words say that it is a call**: "Someone is calling you about an errand. Tap to answer."
   Still no name, no place and no number (SH-17). A push for a call lives 60 seconds; an older one
   would ring for a call that is over.
4. **A call rings for 60 seconds**, as long as the caller's app waits (`call_ring_timeout_seconds`).
   Only the untouched default is changed: a value somebody chose stays.
5. **While the app is open, every other notice is said inside it.** Android shows no notification then,
   so until now an offer or a message that came at that moment said nothing at all. A short message at
   the foot of the screen names what happened and opens the page it is about; it says nothing on the
   page that already shows it. Opening one goes to the side it belongs to: `/requests/…` to the
   customer's, a provider's page to the provider's.

Quiet hours, a person's own "push off" and the kinds that are job-critical do not change.

## Consequences

- A call sounds like a new job. The words tell them apart, and the channel gets a name that covers
  both ("Job alerts and calls"); a channel's name may change, its sound may not.
- The phone rings once, not until somebody answers. A real ringing screen (a foreground service, or
  Android's telecom API) is a later piece of work and is not promised anywhere.
- `notifications-dispatch` may find nothing to send a moment after a call. That is normal.

## Not built

- iPhones: no APNs key (RB-15).
- Calls through a normal phone number: no telephone company is contracted (REPORT §6.3).
