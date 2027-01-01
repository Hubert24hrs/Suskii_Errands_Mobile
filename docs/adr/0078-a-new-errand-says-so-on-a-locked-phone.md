# ADR-0078: The alert for a new errand says that it is one

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-31 |
| Deciders | The owner, 2026-12-31: "Yes, say it clearly" |
| Supersedes | [ADR-0059](0059-job-alerts-ring-for-every-provider-a-job-reaches.md), the words in decision 4. The rest of it stands |
| Related | [ADR-0067](0067-a-call-rings-like-a-job-alert-and-leaves-at-once.md) (a call says that it is one), PRD SH-17, `supabase/functions/_shared/notifications/fcm.ts`, `apps/mobile/lib/app/job_alerts.dart` |

## Context

A new errand rings on a provider's phone with a sound of its own, but its words were those of
every other alert: "You have a new update. Open the app to see it." In a list of alerts nobody can
tell which one is work, and several providers bid on the same errand.

## Decision

1. **The alert says "New errand near you. Open the app to see it."** Still no name, no place, no
   price and no kind of errand (SH-17): these are fetched in the app, after the phone is unlocked.
2. **The same words with the app open**, where the app shows the alert itself.
3. **Every other alert keeps the general line**, and a call keeps its own.

## Consequences

- With the app closed or in the background, Android shows the server's words, so versions 1.5.0
  to 1.6.1 say them from the server deploy on. With the app open they show the general line until
  they are updated.
- The privacy page stays true: the line is a general one and has no name, amount or message in it.
- Somebody who holds the phone learns that its owner takes errands. The app's name on the same
  alert says nearly as much.
