# ADR-0064: An under-18 date closes that account's Meet for a while, not the phone for a year

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-22 |
| Deciders | The owner, 2026-12-22: "don't ban under 18 for a year, just give them a subtle warning telling them they are not 18 years yet" (spelling corrected). Claude Code decided how it is built, including the 30 days, which are `[A]` |
| Supersedes | One layer of OD-37's default (ADR-0026 D5, kept by ADR-0033): "a refused minor's devices barred for 365 days", for a date the person typed themselves. Every other layer of OD-37 stands |
| Related | ADR-0026, ADR-0031, ADR-0033, OD-37, OD-83, RB-17, migrations `20261222130000` onwards, pgTAP `73`, `74`, `76`, `80` |

## Context

Meet asks for a date of birth when somebody joins. Until now a date under 18 refused the account
and recorded every phone the account used, and any account on one of those phones was turned away
for 365 days. The person saw a page that did not say why.

Two things were wrong with that in practice. A mistyped year closed Meet on a shared or family
phone for everybody who uses it. And the refusal did not tell the person the plain reason, that
Meet is for people aged 18 and over.

## Decision

1. **The person is told, kindly, that they are not 18 yet.** One calm page, with a way to ask for
   help if the date was a mistake. The app shows the age next to the chosen date before Continue,
   so that a mistyped year is seen before it is sent.
2. **The account is refused, not the phone.** The account's own row says `refused_minor`. Every Meet
   function and every meet-up function (list, create, join) refuses while it does. The date itself
   is not stored.
3. **It may try again after 30 days** (`meet.retention.age_refusal_retry_days`, `[A]`). Inside that time
   any new date gets the same answer, so that nobody can walk the year back until one passes. The
   30 days open nothing: the account stays refused until a new check-in passes.
4. **What staff do is unchanged.** A suspended or banned account still bars its phones
   (`meet_banned_devices`). A birth date corrected by staff to under 18 still bars the phones too.
   A report that somebody is under 18 still takes them out of discovery at once.
5. **Rows written by self-declared refusals are deleted by the migration.**

## Consequences

- One of the layers in OD-37 is gone. The others stay: Play's Restrict Minor Access for the whole
  app, the device-integrity check, reports from members with an automatic hold, and staff review.
  The owner was told what the phone bar did when the rule changed.
- Terms section 4.1 says every part of Suskii is for people aged 18 and over, so no text tells an
  under-18 to carry on using the rest of the app.
- The published child-safety and privacy pages described the one-year phone rule and change in the
  same release.
- Play's Age Signals API (S-17) stays the next layer to add when it is available in the launch countries.

## Alternatives considered

- **Keep the phone bar and only soften the words.** The owner decided against the bar itself.
- **Let the person pick another date at once.** That would make the question worth nothing: the
  answer would teach the date that passes.
- **Bar the account for good.** People turn 18, and a mistyped year would then need staff every time.
