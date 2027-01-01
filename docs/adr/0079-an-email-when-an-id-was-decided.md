# ADR-0079: An email when an ID was approved or refused

| | |
|---|---|
| Status | Accepted |
| Date | 2027-01-01 |
| Deciders | The owner, 2027-01-01: "Yes" to one short email for each decision, without the ID number in it |
| Related | [ADR-0063](0063-a-provider-is-verified-with-an-id-alone.md), PRD SH-16 and SH-17, OD-105 (the email plan), `supabase/functions/_shared/notifications/mail.ts`, `20261231170000_mail_when_an_id_was_decided.sql` |

## Context

Somebody can apply as a provider on the website alone. An officer then approves or refuses the ID, and the
answer waits in the inbox of an account that nobody has open: there is no phone to send an alert to. People
who were approved did not know that they may work, and people who were refused did not know that they have to
send something again.

Until now the only emails were those of Supabase Auth, such as the code for signing up. The worker that
sends alerts has known a channel called `email` from the start, without a sender for it. Both apps store
that channel as on beside other switches, so the channel alone must never send anything.

## Decision

1. **One email for each decision about an ID.** "Approved" goes out with the step that completes the
   standing, not with each step. "Refused" goes out with the first refusal, and again only when something was
   sent anew and refused.
2. **Only to somebody whose phone does not tell them:** no phone that takes alerts, or alerts switched off.
3. **`private.notify` decides it** and names the email on the event (`mail`), as it decides everything else
   about a notice. The worker sends an email only for a notice that names one. Nothing else goes out by email.
4. **The email says nothing about the person:** no name, no kind of ID, no number, no reason. It says what
   was decided and links to the page that says the rest.
5. **The address is read at the moment of sending**, only if it was confirmed, and is written down nowhere.
6. **A limit for each day** (`mail.max_per_day`, 30). The codes for signing up leave through the same account
   and matter more. Above the limit the email is skipped and recorded as skipped.
7. **Two switches:** `mail.id_decisions` turns the emails off without a deploy; without `RESEND_API_KEY` there
   is no sender, and the notice is done as before.

## Consequences

- Somebody with the app and with alerts on still gets the alert and no email.
- The key is one of Resend's that can only send, for our domain. It belongs to the function alone.
- A notice older than `notifications.push_max_age_minutes` (two hours) is dropped as before, email included:
  after a long outage the person finds the answer on the website.
- The privacy page stays true: it names Resend for account emails, with the address and the text.
- `notification_deliveries` says for each email whether it went out (`channel` email, `provider` resend).

## What was not chosen

- **An email for everybody, with or without the app.** Twice the same news, and the day's number would be
  used up sooner.
- **An email for each step.** An ID is a number and a photo; two emails a minute apart about one card confuse.
- **Putting the reason into the email.** It would tell whoever reads the mailbox something about the ID.
