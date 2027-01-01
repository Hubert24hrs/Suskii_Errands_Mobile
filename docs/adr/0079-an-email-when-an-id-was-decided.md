# ADR-0079: An email when an ID was approved or refused

| | |
|---|---|
| Status | Accepted |
| Date | 2027-01-01 |
| Deciders | The owner, 2027-01-01: "Yes" to one short email for each decision, without the ID number in it |
| Related | [ADR-0063](0063-providers-verified-with-an-identity-document-alone.md), PRD SH-16 and SH-17, OD-105 (the email plan), `supabase/functions/_shared/notifications/mail.ts`, `supabase/functions/notifications-worker/handler.ts`, `20261231170000_mail_when_an_id_was_decided.sql` |

## Context

Somebody can apply as a provider on the website alone. An officer then approves or refuses the ID, and the
answer stands on the verification page, where the person sees it the next time they look. Nothing tells them to
look, because there is no phone to send an alert to. People who were approved did not know it, and people who
were refused did not know that they have to send something again.

Until now the only emails were those of Supabase Auth, such as the code for signing up. The worker that
sends alerts has known a channel called `email` from the start, without a sender for it in production. Before
version 1.6.1 the app and the website stored that channel as on when somebody changed any other switch, so the
channel alone must never send anything.

## Decision

1. **One email for each decision about an ID.** "Approved" goes out with the step that completes the
   standing, not with each step. "Refused" goes out with the first refusal of what was sent, and again when
   something was sent after that and refused, be it the number or the photo alone.
2. **`private.notify` names the email on the event** (`mail`), whatever the person set for alerts: it is about
   their own application. The worker sends an email only for a notice that names one. Nothing else goes out by
   email.
3. **Only when no alert reached a phone.** The worker tries the alert first and knows the answer: no phone,
   alerts switched off or held back by quiet hours, an app that was deleted (as soon as Google says so), or
   Google out of order. It is the one thing about a notice that the worker decides, because nobody else can
   know it. An alert that arrived on one phone has arrived, also when the line to a second phone breaks.
4. **The email says nothing about the person:** no name, no kind of ID, no number, no reason. It says what
   was decided and links to the page that says the rest. Nor does it say what the person may do now: an
   approval also goes to somebody who is suspended, or who has not filled in the provider form yet.
5. **The address is read at the moment of sending**, only if it was confirmed, and is written down nowhere.
6. **A limit for each day** (`mail.max_per_day`, 30). The codes for signing up leave through the same account
   and matter more. Above the limit the email is skipped and recorded as skipped.
7. **An email holds nobody up and leaves nothing behind.** The notices that name one come last in a run, so no
   other alert and no call waits for the mail company, and all emails of a run share ten seconds. A refusal that
   would stay the same ends it at once: every answer from 400 to 499 that Resend gives a name to, the used-up
   emails of the day or the month among them. Two of those pass by themselves, too many requests in a second and a first try that is still being
   answered; like a fault of theirs or no answer at all, they are tried seven times, once a minute. That makes
   about seven minutes, and fewer when calls start runs in between. Then the event is closed and the delivery is
   recorded as failed. The health check warns for an hour and does not fail, so a mail company that is away
   stops no deployment. The person finds the answer on the website.
8. **Two switches:** `mail.id_decisions` turns the emails off without a deploy; without `RESEND_API_KEY` none
   goes out, and the notice is done as before.

## Consequences

- Somebody with the app and with alerts on still gets the alert and no email. Whether the phone shows it, the
  server cannot see: the app registers the phone also when Android was told to show no notifications. Such a
  person gets neither and learns it when they open the app. That was so before; an app version can change it.
- The key is one of Resend's that can only send, for our domain. It is a secret of the project, which every
  function of the project could read; only this worker does.
- The idempotency key names the project and the notice, because two of our systems may send through one
  account and each counts its notices from 1. Resend remembers it for a day, so an answer that got lost does not
  become a second email. An answer 409 is a refusal: it does not prove that an email went out.
- In rare cases both arrive: when the answer of Google or that of Resend gets lost.
- An alert goes to the phone seen last first. While none has it, a broken line ends the try, and all of them are
  asked again a minute later; once one has it, a broken line costs only its own phone.
- When our own worker stands still for two hours (`notifications.push_max_age_minutes`), the notice is dropped
  as before, its email included.
- The privacy page stays true: it names Resend for account emails, with the address and the text.
- `notification_deliveries` says for each email whether it went out: `sent`, with `provider` resend. Without the
  key each of these notices has a row there too. In production it says `skipped`, with `no_sender_configured`, or
  with `push_was_sent` when an alert went out; people with alerts off had no row before. On staging the practice
  sender writes `sent` with `provider` console, and nothing leaves.
- Every step on a country's list (`kyc_steps_provider`) counts as the ID. Today that is the number and the
  photo everywhere; with a third one, the words "your ID" and the rule for a second refusal, which compares
  two halves, need another look. A step whose notices have titles of their own gets no email by itself.

## What was not chosen

- **An email for everybody, with or without the app.** Twice the same news, and the day's number would be
  used up sooner.
- **Looking for a phone when the decision is made.** The address of an app that was deleted still stands there
  until the first alert fails.
- **An email for each step.** An ID is a number and a photo; two emails a minute apart about one card confuse.
- **Putting the reason into the email.** It would tell whoever reads the mailbox something about the ID.
- **Trying for hours.** A notice that waits for a quarter of an hour fails the health check, for good reason, and
  the page has the answer all the time.
