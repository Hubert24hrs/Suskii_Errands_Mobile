# RB-06 — Somebody has raised an SOS

| | |
|---|---|
| Owner | Ops (the safety desk) leads; Engineering supports |
| Severity | **SEV1, always.** There is no triage step. A false alarm costs a phone call; the other mistake does not have a price |
| Last rehearsed | **Not yet**, for the procedure as rewritten on 2026-12-20 (owner decisions D1 to D3, migration `20261220170000`: *Show number*, the queue live for the whole desk, nothing to the other person on the errand). Before the rewrite, on 2026-10-26, the system half was rehearsed on staging, escalation and the *SOS unacknowledged* alert included (rehearsal record below). **The human half has never been rehearsed**: rehearse the console, *Show number*, the handover and the phone tree with each country's desk before that country goes live (RB-08, step 1). This is the one runbook where rehearsal is not optional |
| Related | Spec SH-24, AD-21; OD-25; owner decisions D1 to D3 of 2026-12-20 ([AUDIT-2026-12-20](../audit/AUDIT-2026-12-20.md)); `docs/plan/threat-model.md`; RB-01, RB-07, RB-08, RB-13, RB-17 |

## Read this first

**Suskii is not an emergency service and cannot send help.** No SOS partner is contracted. Client
action 12 (a partner in Lagos, AURA/Rescue.co later) has not started. `public.sos_partners` ships
empty, and `integration` can be `api`, `console` or `phone`: until a partner exists, **every
escalation is a person on the desk picking up a telephone**. The app says so from the first build
made after `20261220170000` merges, and the website once its own change ships
(`fix/web-copy-matches-product`); both tell the person to call the emergency services first.

**What the person may have been told.** App 1.6.0 (build 36), and the website until its change
ships, still say the alert goes to "the local security partner and your trusted contacts, with
your live location", and afterwards that "Help has been notified". None of that happens. On the
call, say plainly who you are, that Suskii cannot send help, and that they should call the
emergency services if they have not.

That is not a reason to delay this runbook. It is the reason to have it: the fallback *is* the
procedure right now, and it needs to be written down before somebody needs it.

**During the release of 1.6.0 there are two backends** (RB-08, lines b to h of *Phase B*). The deployed
console shows production only. An alert from somebody still on 1.5.0 is on the old backend, and so is
the alarm email until line e: open the second console, or use the SQL, in RB-08, *Who watches the old
backend*.

**An SOS reaches the person who raised it and Suskii's staff, nobody else** (owner, 2026-12-20,
D1). The other person on the errand learns nothing: not the alert, its status, its location or the
desk's notes, and not that one exists. Nothing is sent to the person's trusted contacts. Raising
or closing an alert sends no push notification, text message or email to the person or to anybody
outside Suskii; the only message it causes is the on-call email when an alert is left
unacknowledged (below).

**Who works the queue:** super admins, support agents and country admins, each signed in with a
second factor (D3). Support agents and country admins see, and can act on, only alerts raised by
people in the countries they cover; super admins see every country. A country that no support
agent or country admin covers is worked by super admins alone. **Nobody sees an alert raised on an
errand they are on**, as its customer or its provider, whatever their role, and nobody works an
alert they raised: the rule disputes keep. Their console simply does not show it, so the rest of
the desk has it. It is not hidden completely: the live feed still delivers the alert's id to their
browser, with nothing else, and somebody who reads the browser's own traffic could tell that an
alert they cannot open was raised and later changed. A super admin, or anybody who covers every
country, could tell from that alone that it is the one on their errand. Whether a member of staff
may work the desk while they are on an errand is the owner's call (audit 2026-12-20, S2.1).

**What nobody can do yet.** Every step below uses only what exists. These do not exist, so no step
asks for them:

- Send anybody to the person. There is no partner, and Suskii dispatches nothing itself.
- Follow the person on a map. An alert carries at most one location, sent once with it and never
  updated. The mobile app sends one only from the first build made after `20261220170000` merges,
  and only if the phone already lets the app use its location, and it may be the phone's last
  known position, up to five minutes old, or only approximate, where the phone allows the app only
  an approximate location; app 1.6.0 (build 36) sends none. The website sends one if the browser
  allows it. The console shows the point with no time and no accuracy, because none is recorded.
- Reach somebody who has not given a number yet. Since 2026-12-21 (OD-79, migration
  `20261221120000`) every account gives a mobile number when it signs up, and *Show number* gives
  it. An account made before the app asked (app build 37 and earlier) is asked at its next launch
  of the app or the website, and has no number until then. Nobody signs in with the number, and no
  text message confirms it yet, so it can be mistyped. The console shows no email address, and
  there is no in-app message from the desk.
- Tell or read the trusted contacts. No staff role can read them and nothing sends them anything.
- See a shared trip. No staff role can read `trip_share_links`, and a link's secret part is stored
  only as a hash. If the switch is on and the person shared their trip, ask whoever got the link to
  open it and tell you what the map shows.
- Hear a new alert. The console makes no sound (AD-21 asks for one; it is not built), so the SOS
  page has to be open and watched.
- Have an acknowledged alert watched. Once somebody acknowledges, no timer, alarm or reminder looks
  at it again.
- Open the errand from the alert, or see the errand's addresses, in the console (audit 2026-12-20,
  rb06-5).

## What the system does on its own

1. `public.raise_sos` records the alert, with the errand and the one location if they came, and
   broadcasts `sos.raised` to `ops:sos` and to the raiser's own `user:` topic. Nothing goes to the
   errand's `job:` topic. Pressing SOS again while an alert is open for the same person and errand
   joins that alert instead of starting another.
2. The console's **SOS alerts** page shows it, as *Active*: live through `ops:sos`, and read again
   every 10 seconds while the page is showing, whatever the live feed does. The page says whether
   live updates are connected. `ops:sos` carries the alert's id and nothing else, because a topic
   cannot be limited to a country or kept from a desk member who is on the errand; the page reads
   each alert again through the country-scoped read. Only the database sends on `ops:sos`: no
   console or app can put an alert on it.
3. If nobody acknowledges within the configured window, **three minutes** per AD-21
   (`sos_escalate_after_minutes`), the `sos-escalate` cron (running **every minute**) stamps
   `escalated_at`, broadcasts `sos.escalated` and raises the alarm louder. Because the job runs on
   the minute, escalation lands **between three and four minutes** after the SOS, not at three
   exactly (2026-10-13: 233 s locally; 2026-10-26: 201 s on staging). Train the desk on three; do
   not promise anybody three.

   **"Louder" is the SOS alarm.** Nothing reads the outbox's `sos` events, so with no console open
   an escalated SOS would sit unheard (rehearsal record). A Cloud Monitoring uptime check asks
   `health?scope=safety` every minute (five on staging), from three regions;
   `public.get_safety_alarm()` answers 503 while any escalated SOS is still `open`, and two failing
   regions raise the **CRITICAL** alert *"SOS or child-safety report waiting"* to the on-call addresses. Expect it
   **one to two minutes after the escalation**, so four to six after the SOS, where the check runs
   every minute; on staging's five-minute check it took 5 min 13 s. The check and the alert exist
   only in an environment whose Terraform was given the project and the monitoring key. The alert
   clears itself when somebody acknowledges. It is an email, which is not a pager: a live country
   still needs the console staffed, and the alert is for the minute when it is not.

   **The same alert fires for two other things.** Its text says so since 2027-01-01, and it comes again
   every hour until somebody has it, in an environment that has had an `infra-deploy` since:
   - **A child-safety concern** waiting for somebody: a report in Meet, about a meet-up or about an
     errand that nobody has taken, or one that was taken, or a case, past its two hours. That is
     RB-17 section 1, not this runbook.
   - **The database cannot answer**, on purpose: not knowing whether somebody is waiting is
     treated as somebody waiting. On 2026-11-30 that is all it was
     ([INCIDENT-2026-11-30](../audit/INCIDENT-2026-11-30.md)).

   Open the SOS alerts page first. If it shows an escalated alert that is still *Active*, this
   runbook. If it shows none, ask Engineering which it is: `select public.get_safety_alarm();` as
   the service role, or the body of `health?scope=safety` read with the monitoring key, gives
   `unacknowledged` (escalated SOS alerts), `meet_child_safety_open` and `meet_child_safety_late`
   (Meet reports), `child_safety_reports_open` and `child_safety_reports_late` (reports about a
   meet-up or an errand) and `child_safety_cases_late`. An SOS count your page does not show is an
   alert outside your countries: hand it to a super admin now. Every child-safety count is RB-17
   section 1. A check that could not reach the database is RB-01, and the SOS queue is then checked
   by SQL.
4. Status moves `open → acknowledged → dispatched → resolved`, with `false_alarm` as the other end.
   Every change goes through `update_sos_incident`, which writes an audit row
   (`sos.update_incident`: the status before and after, and whether a note came, not its words)
   and tells the raiser's `user:` topic. *Resolved* and *False alarm* close the alert, and a closed
   alert cannot be reopened (`ERR_ILLEGAL_TRANSITION`). Until it closes, the function still accepts
   any status after any other, `open` included. The console offers **Acknowledge** on an alert
   nobody has acknowledged, **Mark dispatched** on an acknowledged one, **Save note** on either of
   those, and **Resolve** and **False alarm** on any open alert. Nothing but Acknowledge and closing
   is offered before Acknowledge, because any change stamps the acknowledgement and stops the
   escalation.

The three-minute clock is the only automatic thing here, and the first acknowledgement stops it.
Everything after it is people.

**`raise_sos` and `sos_contact_phone` are deliberately kept away from the AI.** Both are on the
deny list in `services/ai/tools/allowlist.json` with a written rationale: an emergency must never
depend on a model understanding somebody. A human taps the button, or the button did not get
tapped.

## Symptoms

A new row on the **SOS alerts** page: at once while live updates are connected, within 10 seconds
when they are not, while the page is showing. Then, if nobody acknowledges, an *Escalated* time on the alert, and one to two
minutes later the email of the alert in step 3. There is no ambiguous version of the row; the email
can also mean a Meet report or a database that cannot answer (above).

## Impact

A person may be in danger. Everything else on the incident board waits.

## Immediate actions (first 60 seconds — not five minutes)

1. **Acknowledge in the console.** Open the alert on the SOS alerts page and press
   **Acknowledge**. This stops the three-minute escalation, clears the alarm for this alert and
   tells the rest of the desk it is being handled. **From this moment nothing else watches the
   alert: it is yours until it is closed or you hand it over** (Resolution, step 5). Acknowledging
   is not resolving.
2. **Call the person who raised it.** Press **Show number**, then the number itself, which is a
   call link, or dial it.
   The number is shown until the alert is closed, only to staff who cover the person's country,
   and each time it is shown the audit log records it first. Do not wait on anything else.
   - *"No phone number is on file for this person"*: you cannot reach them. Treat it as no
     answer and go to step 4. It means the account was made before the app asked for a number and
     the person has not opened the app or the website since (see *What nobody can do yet*).
   - The number was typed by the person at sign-up and no text message has confirmed it. If it is
     wrong, unreachable or switched off, treat it as no answer and go to step 4.
   - *"You cannot see this number"*: the person is outside the countries you cover. Hand the alert
     to a super admin, or to a colleague who covers that country, by phone, now.
3. If they answer and are safe: close it as **False alarm**, with a note. Do not skip the note: a
   pattern of false alarms from one account is itself a signal. **The person who raised the alert
   can read every note**, so write only what you would say to them: what happened and what you
   did. Nothing about the other person on the errand, no internal remarks, no number and no
   location.
4. If they do not answer, cannot be reached, or answer and are not safe: **call the emergency
   services now**, do not investigate first.
   - The alert lists its country's emergency numbers. A short code such as 112 reaches the
     emergency services of the country the phone is in, so it works only from a phone in that
     country. A desk outside the country needs a number that reaches them from where the desk
     sits; finding it is part of the phone tree each country needs before it goes live (RB-08).
   - **Nigeria:** 112 is the national emergency number [V: Nigerian Communications Commission,
     read 2026-12-20]. The same source says five state emergency centres are still to be
     activated, naming none, and that not every response agency has adopted 112 as its only line,
     so a call to 112 may not be answered everywhere. 199 and Lagos's 767 are not verified [A] and
     are not shown.
   - Give them what you have: the location sent with the alert, if any; the country; the
     person's number, if shown. The console shows no time for the location because none is
     recorded: from the app it can be up to five minutes older than the alert (the phone's last
     known one, when no fresh one came within four seconds), from the website up to 30 seconds. It
     can also be only approximate, where the phone allows the app only an approximate location, and
     the console cannot tell how far out it is. It is never updated, so say that the person may
     have moved and that the point may be off. No console screen shows the errand's addresses yet:
     see Diagnosis.
   - `[PARTNER]` Once a partner exists, dispatch through it. Today there is none.
5. Only once help is moving: pull the job context (Diagnosis).

**Stop conditions.**

- **Never wait to confirm it is real.** The three minutes is the system's patience, not yours.
- **Never close an SOS to clear the board.** `resolved` means you know the outcome. Closing cannot
  be undone, and it ends *Show number*.
- **Never tell the other person on the errand about the alert** (D1): not that one exists, not its
  status, not where the person is. If the emergency services need them, the emergency services
  contact them.
- **Never suspend or ban the counterparty as a reflex.** OD-25: what follows a flag is an explicit,
  bounded, audited decision by a person with the authority to take it. In the moment, get help
  moving; the account decision belongs to the review afterwards.
- **Never share the person's location or number with anyone except the emergency services** (or
  a contracted partner, once one exists). Not with the counterparty, not in a general channel, and
  not in the incident channel either (RB-01).

## Diagnosis

Do this **after** help is moving, never before. Each row says who can do it today.

| Check | Where, and who can | What it tells you |
|---|---|---|
| The job | The alert shows the job id as text, not a link: search for it on the console's **Jobs** page, which names the customer and the provider and shows the status, **not the addresses** (rb06-5). The address labels and landmark notes are columns of `public.requests` (`pickup_label`, `pickup_landmark_note`, `destination_label`, `destination_landmark_note`): Engineering reads them by SQL until a screen shows them | Who else is there, and where they were going |
| Location with the alert | The alert itself: a point with no time or accuracy of its own, or *"No location was sent with this alert"* | Roughly where the person was when they pressed SOS, if their device shared it: from the app the position can be up to five minutes older than the alert, from the website up to 30 seconds, and it can be only approximate. Never updated |
| Location trail | `public.job_trail(request_id)`, on the job's page: **super admins only** (and a dispute officer on a disputed job). Support agents and country admins are refused | Where the **provider** has been, recorded only while they are on the job: not the person who raised the alert, unless that is the provider. **Every staff read writes an audit row**, and the job's page reads it again every 15 seconds while it is open (rb06-16), so close the page when done |
| Trusted contacts | **Nobody on staff.** No console screen and no staff read; the numbers are encrypted (ADR-0007) | Cannot be used today. If the person asks you to call somebody, take the number from them on the call |
| Trip share | **Nobody on staff.** On in production since 24 December 2026 (OD-93). While the `trip_share` switch is off, the app and the website hide *Share live trip* (RB-08 has the steps that switch it on) | Only the person who has the link can open it: the provider's position and the destination, until the errand or the link ends |
| Counterparty history | `fraud_flags` (the console's **Risk** page, scoped to your countries), prior reports | Context for the review, **not** grounds for an on-the-spot decision |
| Escalation fired? | The alert's *Escalated* time (`sos_incidents.escalated_at`) | If set, nobody acknowledged in three minutes. That is a desk failure to review |
| Who did what | The console's **Audit log** page, **super admins only**: it holds the newest 200 entries, so type `sos.` in its action filter. For anything older, Engineering reads `audit.log` by SQL where `target_table = 'public.sos_incidents'` and `target_id` is the alert's id | `sos.update_incident` for every change of status, `sos.contact_phone_read` for every *Show number* |

## Resolution

1. Stay on the line, or keep calling, until help has arrived or the person is confirmed safe.
2. Keep a timestamped log as you go, the way RB-01's scribe does: an account written afterwards
   from memory is what this step exists to prevent. **Save note** puts a line on the alert without
   closing it, once it is acknowledged, and the person who raised the alert can read every note
   (Immediate actions, step 3), so the full log stays with you. If the log lives in the incident
   channel, keep the person's number and location out of it (RB-01).
3. Once help is moving, press **Mark dispatched**, with a note saying who was sent and when. The
   alert stays open: *Dispatched* is not closed, and nothing watches it either.
4. Close it when you know the outcome: **Resolve** when the emergency is over, **False alarm**
   when there was none. Both need a note, which is added after any earlier notes and which the
   person who raised the alert can read (Immediate actions, step 3). Closing sends nothing to
   anybody: if the person should hear that it is closed, tell them on the call.
5. Hand over explicitly if your shift ends, or you must leave the desk, mid-incident. Nothing
   watches an acknowledged alert, and the console signs you out after 30 minutes with no mouse
   movement, click, scroll or key press, and asks for a new authenticator code before 12 hours
   have passed since the last one. The console keeps whoever acknowledged first as the alert's
   handler for good, so the handover lives in your log and in a note on the alert (**Save note**),
   not in the handler field. An SOS must never be inherited silently.

## Backout

There is nothing to back out. An SOS raised in error is closed as `false_alarm` with a note, and
that is a complete and honest outcome. An alert closed too soon cannot be reopened: keep helping
the person by phone. If they press SOS again, a new alert starts: on the website, and from the
first app build made after `20261220170000` merges. On app 1.6.0 (build 36), if the SOS screen has
stayed open since the first alert, the first press can open nothing: ask them to close the SOS
screen, open it again and press once more.

## Communication

- **The person who raised it:** stay with them. The phone is the desk's only channel to them.
- **Their trusted contacts:** Suskii cannot reach them today (Diagnosis). If the person asks you
  to call somebody, take the number from them.
- **The other person on the errand:** nothing about the alert (D1). They may be a witness; they
  may be the subject. If the emergency services need them, the services contact them.
- **Head of Trust and Safety and the client:** every SOS, same day, regardless of outcome.
- **Regulator:** not for the SOS itself. If the incident involved a data exposure, RB-07 applies
  separately and its clocks start independently.
- **Press:** nobody on the desk. Route to the client.

## After the incident

- **Within 24 h**, a written timeline with the exact acknowledgement time, from the alert and the
  audit log. If the three minutes elapsed, that is the first finding and it is about staffing, not
  about the person on shift.
- Check the alert's `sos.contact_phone_read` rows in the audit log: each should be somebody who
  was working the alert. Anyone else is RB-07.
- Review the counterparty's account **as a separate, deliberate decision** with the evidence in
  front of the person taking it (OD-25). `suspend_provider` requires an end date, so a permanent
  ban is not something one function call can do. That is deliberate, and it is not to be worked
  around in the heat of an incident.
- Write down where something missing cost time: no number on file, no address on screen, no
  trusted contacts, no live location. People only discover they needed these afterwards, and the
  record is what makes the case for building them.
- `[PARTNER]` Once a partner exists, re-rehearse this whole runbook against them. A phone tree that
  worked in rehearsal against ourselves has proved nothing about them.

## Rehearsal record

| Date | Environment | What ran | Result |
|---|---|---|---|
| 2026-10-13 | Local CLI stack | An SOS raised through the app's own repository, left unacknowledged | Escalated by `sos-escalate` after 233 s, `sos.escalated` in the outbox |
| 2026-10-26 | **Staging** (`suskii-staging`) | `raise_sos` as a rehearsal account (no person involved) at a Lagos point, left unacknowledged; then `update_sos_incident` as a temporary `support_agent` scoped to NG, inside a `DO` block that rolled itself back; then the incident closed as `false_alarm` with a note | Escalated after **201 s**, on the first cron run past three minutes; `sos.raised` and `sos.escalated` in the outbox. On a session without MFA: `ERR_PERMISSION_DENIED`. Acknowledged, with assignee and `ops_ack_at` set; the same key retried answered the same; closed as `false_alarm` with the note and `resolved_at`; reopening refused with `ERR_ILLEGAL_TRANSITION`. **Finding:** both events sat undispatched, because no worker claims the `sos` aggregate, so the escalation alerted nobody. The two rehearsal events were marked dispatched by hand so that no future reader pages on them |
| 2026-10-26 | **Staging**, the alarm (after Terraform created it) | `raise_sos` as the rehearsal account at 11:01:15 UTC, left unacknowledged, the uptime check and the alert policy watched from the Monitoring API; closed as `false_alarm` with a note once the alert had fired | Escalated at 11:05:00 (**225 s**). The check passed in all three regions until the next five-minute round after escalation, then failed in all three from 11:09:00; *SOS unacknowledged* **opened at 11:10:13** and the email reached the on-call address. Closed as `false_alarm` by 11:13:43; `get_safety_alarm()` went back to `ok` at once and the alert **closed itself by 11:16:51**. No finding. The gap from escalation to email is the check period plus one round, so production's one-minute check is what makes the runbook's "one to two minutes" true |

**Nothing rehearsed since the rewrite of 2026-12-20.** The next rehearsal, on staging, with
rehearsal accounts and no real person involved: an alert from an account with a phone number and
one from an account without; *Show number* by a support agent who covers the country and by one
who does not; the alert arriving live on a support agent's console; *Mark dispatched* and a note
saved without closing; a closing note read back from the raiser's side; an alert on an errand
whose provider is also on the desk, which that provider's console must not show; and a handover
between two people mid-alert.
