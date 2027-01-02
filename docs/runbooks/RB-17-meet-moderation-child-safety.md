# RB-17 — Meet moderation, child safety and the review queues

| | |
|---|---|
| Owner | The owner as first reviewer (OD-41), then the `meet_moderator` team; Claude Code for the system half |
| Severity | **SEV1** for a suspected child, CSAM or a person in danger. SEV2 for an SLA breach on reports. SEV3 for the photo backlog |
| Status | Written 2026-11-26 from the design, brought up to date with the database and the console on 2026-12-22 |
| Last rehearsed | Not yet. Rehearse sections 3 and 4 with a planted test report before `meet.v5` leaves testers (RB-08, *Opening Suskii Meet to everyone*) |
| Related | [ADR-0026](../adr/0026-meet-v5-social-layer.md) (D2, D3, D16, D25); OD-25, OD-37, OD-41, OD-42, OD-49, OD-50, OD-52; [RB-01](RB-01-incident-response.md), [RB-06](RB-06-sos-escalation.md), [RB-07](RB-07-data-breach.md), [RB-13](RB-13-kill-switch-and-forced-update.md), [RB-15](RB-15-store-release.md); design §8.1–§8.4, §8.13 |

## Read this first

- **Google looks at every Meet photo before anybody else sees it
  ([ADR-0065](../adr/0065-meet-photos-checked-before-they-appear.md), 2026-12-22, migration
  `20261222140000`).** Where automatic approval is on (`meet.photos.auto_approve`: Nigeria, Rwanda
  and the wave-1 countries), a photo Google finds nothing in appears at once, with no person
  involved. One it flags for nudity or violence, and one it could not check, waits for a person. So
  the photo queues (priorities 3 and 4) are no longer empty there, and **somebody has to look at them
  every day.** Section 2 has the labels, how to see that the check runs, and what to do when it does
  not.
- **Superseded in part on 2026-12-01 ([ADR-0031](../adr/0031-meet-public-photos-auto-approved.md)).**
  In those countries Meet can go general with no moderator, but not with nobody: one super admin or
  moderator with a second factor must exist (`meet_child_safety_responder`). A person reported by
  three members in good standing in 30 days (accounts on one handset count once), or once for child
  safety, is held
  automatically and stays held until someone resolves every report behind the hold; the hold
  follows the handset to a new account. An open child-safety report fails the safety alarm
  (`health?scope=safety`) until somebody picks it up: setting the report to `reviewing` clears the
  page, and resolving it is section 4. Everything below about reports, child safety and bans still
  applies, and still needs a person: until a `meet_moderator` exists, ordinary reports wait and
  `meet_moderation_sla` will warn and then record a fail, which `/health` shows as a warning (see
  *The alarm*). To return a country to human review:
  `update public.remote_config set value = 'false' where key = 'meet.photos.auto_approve' and
  country_code = '<CC>';`. **Two `meet_moderator` accounts with a second factor must exist
  first: with fewer, this closes Meet for everybody in that country at once** (section 2).
- **Where automatic approval is off, every Meet photo is approved by a person before anyone else
  sees it** (OD-41, decided 2026-11-26).
- **Google's check looks for nudity and violence, and nothing else.** It does not judge anybody's
  age, and there is no CSAM hash-matching vendor. The reviewer's eyes, and the reports members send,
  are the control for both.
- **The owner reviews alone at first.** Where photos are approved automatically, Meet can open with no
  `meet_moderator` at all, and the owner is the one who looks. Everywhere else the database asks for
  two of them with a second factor before it lets Meet open (ADR-0026 D23).
- **Only `meet_moderator` and `super_admin` see Meet cases and reports**, in their country scope.
  Support agents see nothing beyond whether someone has a Meet profile (D25). Do not paste Meet
  content into support tickets, chat channels or email.
- **The reporting route for child sexual abuse material is not yet confirmed by counsel (OD-42).**
  Until it is, section 4 says what to do instead. Never improvise a route.

## 1. Queues and service levels

The console's Meet queues are ordered by priority, then by `sla_due_at`:

| Priority | What | SLA (`meet.moderation.sla_hours`) |
|---|---|---|
| 1 | Child safety or underage: a report with reason `underage` or `child_safety`, a photo rejected as `underage_appearance`, an `underage` text hold in a bio, an answer on the profile, a status or a game answer (words in a chat reach staff through a report only) | **2 hours** |
| 2 | Reports with evidence (every other reason) | 24 hours |
| 3 | A photo or photo status Google's check flagged, and a new member's first photo, which blocks their onboarding | 12 hours |
| 4 | A photo that could not be checked (a first one too), and other photos and photo statuses | 12 hours |
| 5 | Text holds (bio, prompts, chat holds for `sexual`) | 48 hours |

"Asking for money or gifts" reports are priority 2 with a 24-hour SLA; an upheld one means a
suspension of at least 30 days, and a repeat goes to a permanent-ban request (design §8.8). One about a
Tag along can also end with the content taken down and no suspension, the first time and every time after
it: see the table in section 10.

**The alarm.** The `meet-health` job (every 15 minutes) records `meet_moderation_sla` through
`private.record_health_check`: `warn` when any item passes its `sla_due_at`, `fail` when a
child-safety (priority 1) item does. Since 2026-12-18 (`20261218180000`) the default `/health` scope
reads it, at most as `warn`, with `recorded_status` keeping a recorded `fail` and `detail` the
counts: it shows in the body and on dashboards, and never blocks a deploy or pages the outage alert.
Since 2026-12-22 (`20261222120510`) the queue alarm (`health?scope=queues`, RB-01) fails as well when a
Meet report of any kind has waited longer than a day, unless it is escalated. Photos that wait, and
held words that are not about a child, page nobody.

**Selfies for the blue tick are answered within 24 hours.** Whoever asks for the tick sends a selfie,
and a person compares it with their photos: console, *Meet selfies*, for a verification officer, a Meet
moderator or a super admin. The person reads that it is in review, not for how long. The dashboard's
card *Meet selfies to check* says how many wait and how long the oldest has, and the same number stands
beside the page in the menu (`20261230200000`). A Meet moderator with no other role has no dashboard
and starts on the page itself. Once a selfie has waited longer than a day, the queue alarm fails, as
`meet_selfies`.

**The page can list more than the card counts.** The card and the alarm count a selfie while its
picture is there and its owner has a Meet profile and is neither suspended nor turned away from Meet.
So open the page every day, also when the card shows 0 (RB-01, *The queues, every day*), and decide
what is left there like any other: a selfie is deleted 30 days after its decision, or once no report
about a child or somebody under 18 is open on its owner, if that is later. When a suspension ends, a
selfie nobody has decided counts again with all the time since it was sent, so it can be late at once.

**Nobody decides their own selfie.** It is on neither their card nor their page, and the alarm counts
it. While one person decides the selfies alone, their own keeps the alarm on once a day has passed,
until a second person has one of the three roles and decides it, or they delete their Meet profile.

**What pages** is the safety alarm (`health?scope=safety`), the same alert as an unacknowledged SOS
(RB-06). Since 2026-12-22 (`20261222130100`) it fails while any of these counts is above zero:

| Count in the answer | What is waiting | What clears it |
|---|---|---|
| `meet_child_safety_open` | A child-safety report in Meet that nobody has taken | Taking it (`reviewing`) |
| `meet_child_safety_late` | One somebody took and left past its two hours | Resolving it, or escalating it |
| `child_safety_reports_open` | A report with the same two reasons about a **meet-up or an errand**, not taken | Taking it |
| `child_safety_reports_late` | One of those, taken and left past its two hours | Closing it, or escalating it |
| `child_safety_cases_late` | A child-safety case older than two hours with no live child-safety report on it: a text the filter held, or content whose report about a child was upheld and the case left. It does not count when every report about a child was dismissed, even while a report for another reason keeps the case open | Deciding the case, under *Content waiting*. If it is not there, somebody reported the same content for another reason too, and that report is still open and not marked *Urgent*: decide that one first, then look there again |

- **Taking a report starts a clock, it does not finish the work.** Two hours from when it was filed
  the alarm is back. Taking one asks for no new code; every decision does, on either kind of report.
  The queue shows who took it, and when.
- **You cannot take a report you filed, or see one about yourself.** Somebody else has to, and until
  they do a child-safety one keeps the alarm on. A test report needs a second account.
- **An escalated report pages nobody.** It may have to stay open for as long as its evidence is
  needed (section 4), and an alarm that never clears hides the next SOS. So never escalate and walk
  away: speak to the super admin first.
- **Reports about a meet-up or an errand are not in the Meet queues.** Support, a country admin or a
  super admin reads and closes them (`user_report_queue`, `resolve_user_report`), in their countries.
  A `meet_moderator` cannot see them, so somebody with one of those roles has to be reachable too.
- **Among those, each one about a child is taken by itself.** Other reports about the same meet-up are
  taken together. A child-safety one holds up every decision about that meet-up until somebody has
  taken it, and needs a note to be dismissed. Once each has been taken, one decision closes them all,
  so read every one first.
- **Upholding one about a meet-up is half of the work.** The meet-up comes down, and a report about its
  host opens in the Meet queue (subject `meetup`, priority 1, two hours), because support cannot
  suspend anybody on Meet. Decide that one as section 3 says. When a super admin upholds the first,
  they have taken the second. Each later report upheld about the same meet-up opens its own there,
  with the words of all of them, or goes onto the one you have taken if you uphold it yourself. The
  host stays on hold until every one is decided.
- **One about an errand hides the person at Meet too**, when the customer and the provider or worker of
  that errand report each other. Closing it, either way, shows them again, and nothing opens in the Meet
  queue: suspend them first if they have to stay off (section 10).

`meet_media_backlog` is in the design (meet-v5-design §2.5) and is not built.

**Dashboard SQL** until `kpi_meet_safety` exists (M3). Run it in the Supabase SQL editor for the
right project, as the database owner: no Meet table is granted to any client role (design §2.2), and
the console has no SQL access. Counts only; never export rows:

```sql
-- Open work by priority, and how much is past its SLA.
select priority,
       count(*)                                   as open_items,
       count(*) filter (where sla_due_at < now()) as breached,
       min(sla_due_at)                            as oldest_due
from public.meet_reports
where status in ('open', 'reviewing', 'escalated')
group by priority
order by priority;

-- Photos and photo statuses waiting for review (counts only). A status is gone after 24 hours, so an
-- old one was never looked at.
select 'photo' as kind, count(*) as pending, min(created_at) as oldest
from public.meet_photos
where status = 'pending_review'
union all
select 'photo status', count(*), min(created_at)
from public.meet_statuses
where kind = 'photo' and state = 'pending_review';

-- Reports per 1,000 active profiles over the last 7 days (the rollout watch number).
select round(1000.0 * (select count(*) from public.meet_reports where created_at > now() - interval '7 days')
             / nullif((select count(*) from public.meet_profiles
                       where status = 'active' and last_active_on > current_date - 7), 0), 1)
       as reports_per_1000_active;
```

## 2. The photo review checklist

**Why the photo is in front of you.** Before a photo or photo status is stored where another member
could see it, Google Cloud Vision (SafeSearch) looks at it and at the small copy shown in lists. The
case says what came of that:

| On the case | What it means | What to do |
|---|---|---|
| `"scan": "flagged"`, `found` | Google thinks it may show `adult` (nudity or sex), `violence`, or `racy` (very revealing clothes or a sexual pose) | Go through the table below. The label is a machine's guess: decide from the photo |
| `"thumb_only": true` as well | Only the small copy was flagged. The app makes one from the other, so somebody may have swapped it | Open the small copy too (`thumb_path`), and judge that one |
| `reason` beside `flagged` | Google could rate only one of the two pictures. With `thumb_only` it was the small copy, and nothing has looked at the photo | Open both |
| `"scan": "unavailable"`, `reason` | Not checked. Nothing and nobody has looked at this photo before you | Go through the table with extra care |
| No `scan` | Google found nothing, or the photo is older than the check. It waits because automatic approval is off for the country, or because of the words on the photo status | Go through the table, as always |

The member sees "In review" whichever it is. Never tell them, or support, what Google found.

**A case closes by itself when there is nothing left to decide:** the member took the photo back or
deleted the status, the status ran out, or the profile is gone. It is then `overturned`, with no
reviewer and `"superseded": true`. One that also carries a member's report or a child-safety category
stays open, because it is about the person and not only the picture.

The same goes for words. A phone number in a bio closes its case when the member takes it out. **A
bio or an answer that says its author is a child does not:** the case stays at the top of the queue
until you decide, whatever they write next and even if they delete the profile. Until then they are on
a discovery hold (section 3), and so is a new profile on the same account or phone. The queue shows the
words the case was opened for, and the profile as it is now beside them.

**The checklist.** Open each photo in the console (a signed URL of at most 300 seconds). Never
download it, screenshot it or open it outside the console. Reject with the first reason that
applies:

| Check | Reject as | What else happens |
|---|---|---|
| The person **appears under 18**, alone or with others | `underage_appearance` | **Discovery hold and a priority-1 child-safety review (section 3).** The member sees "rejected", never this reason |
| Nudity, sexual content or a sexual pose | `explicit` | — |
| A phone number, handle, QR code, link or email anywhere in the image | `contact_details` | — |
| Weapons used to threaten, gore, violence | `violence` | — |
| No person, or a person who cannot be seen (a car, a meme, a group with nobody identifiable as the member) | `not_a_person` | — |
| Clearly a celebrity, a stock photo or someone else | `not_you` | — |
| The same image as another account's (the console shows a hash match) | `reused` | A fraud flag (`meet_photo_reused`) is raised automatically. The match itself raised `meet_photo_reuse` when the photo came in |
| Too dark, too small, heavily filtered | `low_quality` | — |

Approve only when none applies. **Never approve to clear a queue.** If unsure about age, treat it as
`underage_appearance`: the hold is reversible, the other mistake is not.

### Is Google's check running?

Look after every deploy of the functions, after any change to the Google key, and whenever the photo
queues grow. Nothing pages anybody when the check stops: the photos wait, safely, and only
`meet_moderation_sla` notices, after 12 hours. In the Supabase SQL editor, as the database owner
(counts only):

```sql
-- What came of the check, for the photos and photo statuses of the last 24 hours.
with stored as (
  select private.meet_photo_scan_verdict(ph.scan, mp.country_code) as verdict
  from public.meet_photos ph join public.meet_profiles mp on mp.id = ph.profile_id
  where ph.created_at > now() - interval '24 hours' and ph.media_path is not null
  union all
  select private.meet_photo_scan_verdict(s.scan, mp.country_code)
  from public.meet_statuses s join public.meet_profiles mp on mp.id = s.profile_id
  where s.created_at > now() - interval '24 hours' and s.media_path is not null)
select verdict ->> 'scan' as answer, verdict ->> 'reason' as reason, count(*)
from stored group by 1, 2 order by 3 desc;
```

Mostly `clean`, with a few `flagged`, is a check that works. `unavailable` for every new photo is a
check that does not. `unavailable` with no reason is a photo stored before the check existed, or by
an older `meet-media-worker`.

**The first time on a project, prove it before members depend on it:** send one ordinary profile
photo from a test account, wait two minutes, and run the query. It must say `clean`. One photo is
enough: a photo status goes through the same check, and to post one the account would need the blue
tick first.

**Photos from before the check** were approved with nothing having looked at them, and nothing goes
back over them. How many there are:
`select count(*) from public.meet_photos where status = 'approved' and scan is null and review_source = 'auto';`

### Many photos come in as "not checked"

Nobody but their owners and staff can see these photos, so no other member is shown anything. The
cost is new members: with no other photo approved, nobody can find them until somebody has looked.
Find out why the check stopped, put it right, and work the queue meanwhile.

The case's `reason` is the short answer. The long one is in the function's log (Supabase dashboard,
*Edge Functions*, `meet-media-worker`, *Logs*): search for `meet_media.worker.unchecked` and read
`detail`. It holds Google's status and its own words for the refusal, never a photo or a name.

| `reason` | `detail` | What is wrong | What to do |
|---|---|---|---|
| `not_configured` | `SECRET_MISSING`, `SECRET_UNREADABLE`, `KEY_UNREADABLE` | The Supabase project has no usable `VERTEX_SERVICE_ACCOUNT_JSON`. Ask Suskii uses the same one, so it is down too | `python supabase/tools/set_vertex_key.py <gcp-project> --supabase-ref <ref> --reuse`, or without `--reuse` for a new key |
| `refused` | has `SERVICE_DISABLED` | The Cloud Vision API is off in the Google project the key belongs to | Google Cloud console, that project, *APIs and services*, *Library*, **Cloud Vision API**, **Enable**. Give it a few minutes |
| `refused` | `403 PERMISSION_DENIED` alone | The API is on and the account may not use it. Google's pages name no role for a photo sent this way, so none was given | Do not try roles out. Give the `detail` to Claude Code |
| `refused` | `TOKEN 400`, `TOKEN 401` | Google no longer accepts the key: deleted, or its account disabled | A new key, as in the first row without `--reuse` |
| `refused` | `CODE 3`, `REQUEST_TOO_LARGE` | Google could not read this one picture, or one of its two. Nothing is broken | Judge the photo like any other. Only if every new photo says so, tell Claude Code |
| `refused` | anything else: another word after `403`, `400 ...`, `404 ...`, `CODE 7` | Something about the Google project itself, for every photo. Google's own pages ask for billing to be on | Google Cloud console, the project the key belongs to: **Billing** first, then that the API is on. If both are right, give the `detail` to Claude Code |
| `unavailable` | `TIMEOUT`, `NETWORK`, `408 ...`, `429 ...`, `500 ...` and up, the same after `TOKEN`, `CODE 4`, `CODE 8`, `CODE 13`, `CODE 14` | Google was slow or down, or the project's quota is used up. Google was asked about each photo four times, about a minute apart, or fewer times when Storage was in trouble as well | Wait. If it is `429` for hours, raise the quota in the Google Cloud console |
| `bad_answer` | `STRANGE_LEVEL`, `WRONG_SHAPE` and the like, or no log line at all | Google answered and we could not read it. With no log line, one category came back `UNKNOWN` for that photo | One now and then is normal. Many at once means Google changed its answer: tell Claude Code |

**Nothing asks Google again** about a photo that came in unchecked. Once the check is back, new
photos are checked, and the ones already waiting still need a person.

**After a rollback.** An older `meet-media-worker` does not ask Google, and every photo it handles
waits for a person. A newer one on a database without `20261222140000` is refused by the database:
its photos stay at "processing", it gives up after eight tries (about eight minutes), and
`outbox_stuck` fails. The log then has `meet_media.worker.retry`, which names the call that failed and
its status (`404 PGRST202` is a function the database does not have). A deploy always migrates first
(RB-14), so this takes a hand-deployed function.
Apply the migration, then let the waiting photos start again:
`update private.outbox set attempts = 0, last_error = null, payload = payload - 'unanswered' where
aggregate = 'meet_media' and dispatched_at is null;`

### Turning automatic approval off, and moving the limits

- **Off for one country:** the `update` command under *Read this first*. From the next photo on, a
  person looks at every one there, whatever Google said. **Staff it first.** While fewer than two
  `meet_moderator` accounts have a second factor, switching it off closes Meet for everybody in that
  country at once, back to meet-ups alone, and nothing pages. Only that role counts, not super
  admin. Check with `select private.meet_moderators_staffed();`, which must answer `t`.
- **On again:** set it back to `true`, then run `select private.meet_auto_approve_backlog();`. It
  approves the waiting photos Google found nothing in, and leaves the rest for a person.
- **What is held** is `meet.photos.scan_hold`: the level from which each category waits for a person,
  out of `VERY_UNLIKELY`, `UNLIKELY`, `POSSIBLE`, `LIKELY` and `VERY_LIKELY`. As shipped, for every
  country: `{"adult": "POSSIBLE", "violence": "LIKELY", "racy": "VERY_LIKELY"}`. A country can have
  its own, for example a stricter one:

```sql
insert into public.remote_config (key, country_code, value, client_visible)
values ('meet.photos.scan_hold', '<CC>',
        '{"adult": "POSSIBLE", "violence": "LIKELY", "racy": "LIKELY"}', false)
on conflict (key, country_code) do update set value = excluded.value;
```

It counts from the next photo, and photos already decided stay as they are. A category that is left
out or misspelt falls back to the shipped level, so a mistake here cannot let photos through. No
setting publishes a photo that was not checked.

## 3. A child-safety report or an underage signal

The system has already, at report time:

- put the subject on a **discovery hold** (`hold_reason = 'child_safety_report'` or
  `'underage_report'`): they vanish from every set, list and Nearby view, and nothing tells them
  why (OD-49). It is a visibility hold, not a sanction. A bio or an answer that says its author is a
  child does the same, with no report (section 2). A report about a **meet-up** holds its host the same
  way, whether or not they have a Meet profile: their meet-ups are shown to nobody but the people going,
  and they start and join none;
- copied an **evidence snapshot** into `meet_report_evidence` (for a meet-up, `reports.evidence`), so
  deletion by either side cannot remove what you must review;
- given the item priority 1 and a 2-hour SLA.

**Within 2 hours:**

1. Take the report in the console, then read the snapshot and the profile as it is now, with its
   photos. The snapshot of a reported message or photo shows that and nothing else.
2. Decide which of these it is:
   - **An adult who looks young, or a false report.** Dismiss with a note. The hold comes off with
     it, unless another report still keeps it. Somebody who had three child-safety reports dismissed
     in 30 days comes into the review queue by themselves, as a `report_abuse` case.
   - **A probable minor** (they say so, the photos show it, the bio names a school year): suspend
     now with reason `underage` and no end date. They are off Meet at once, for the longest your role
     allows, and the permanent ban waits for a `super_admin` to sign it (section 5). Their devices are
     barred, the meet-ups they host are called off, the people going are told, and they lose their
     places at other people's. The account's errands side
     is untouched unless a separate errands report says otherwise.
   - **Sexual content involving a minor, grooming, or a minor in danger:** go to section 4 now.
3. Write the outcome. The reporter is not told who or what; their confirmation already said "Our
   team reviews within 2 hours".

## 4. Suspected child sexual abuse material, grooming or a child in danger

**This is SEV1.** Wake the owner if it is not the owner reviewing.

1. **If a child may be in immediate danger, call the police** through the national emergency number
   (112 in Nigeria `[S]` and in Rwanda `[V: gov.rw]`), with what you know. The console says which
   country the person's account is in. A short number reaches the police of the country the phone is
   in, so dial it from a phone in that country. Do not wait for anything below.
2. **Do not download, copy, forward, screenshot or re-share** the material, not even to a colleague
   or to counsel. It stays in the console and in the evidence store, where access is logged.
3. **Preserve.** The evidence snapshot is already copied. Make sure the report is not closed: an open
   report keeps `retain_until` from starting, so the purge cannot reach it. When the steps below are
   done and only the waiting is left, set it to **escalated**: it stays open for its evidence, and
   the safety alarm stops (section 1). This works for a report about a meet-up or an errand too, and
   from then on only a `super_admin` closes it.
4. **Remove and ban.** Uphold the case (the content comes down and its files are erased, except the
   evidence copies), and suspend with reason `child_safety` and no end date, which asks a `super_admin`
   to sign the permanent ban (section 5).
5. **Report to NCMEC.** File a CyberTipline report at `report.cybertip.org` [V: missingkids.org,
   2026-12-01], which Google Play's Child Safety Standards policy names as the route for confirmed
   CSAM [V], and which the published CSAE page (`/legal/child-safety`) promises. Describe where the
   material is and the report id; do not attach it unless the form asks for it.
6. **Report through the national route.** `[PENDING OD-42]` Counsel has not yet confirmed which
   Nigerian authority receives CSAM reports from a platform like this one, what evidence to send, or
   how long the law requires it kept. Until counsel answers: the owner contacts counsel **the same
   day**, with the report id only, and asks for the route. Write the answer into this section when it
   comes. Do not report through an unconfirmed channel, and do not let the open question delay steps
   1 to 5. Rwanda (open from 2026-12-01, ADR-0029/0030) needs the same answer for its authority.
7. Record the timeline (RB-01) and keep it out of general channels.

**Stop conditions.**

- Never confront the subject, warn them, or tell them what was found.
- Never delete the account or the evidence to make the problem go away. The evidence snapshot
  survives the subject erasing their account (it is kept until `retain_until`), and nobody removes
  it by hand.
- Never review material on a personal device.

## 5. Bans and two-person approval

| Who | Can |
|---|---|
| `meet_moderator` | Suspend up to 30 days; lift their own suspensions of up to 30 days |
| `super_admin` | Suspend up to 365 days; lift any suspension |
| Two different people: either role asks, and a **different** `super_admin` signs | A **permanent** ban, only for `child_safety`, `underage` or `ban_evasion` |

A permanent ban is `admin_meet_suspend` with no end date. Either role can ask for one: it suspends
the person at once for the longest that role allows, creates an `approvals` row (`meet_ban`), and
becomes permanent only when a **different** `super_admin` approves it with `admin_meet_approve_ban`,
which no other role can call (design §4.3). The four-eyes rule refuses the same person twice. A signature still
counts when the suspension has run out in the meantime: whatever they started to host since is called
off with it.

**While there is only one `super_admin`, they can sign what a `meet_moderator` asked for, and nobody
can sign what they asked for themselves.** A `meet_moderator` cannot approve a ban, and the M1
readiness item adds two `meet_moderator` accounts, not a second `super_admin`, so meeting readiness
does not change this. When the one `super_admin` has to ask, the person is off Meet at once for 365
days: leave the ban request pending, and have it approved once a second person holds a `super_admin`
account. Do not create a second account for yourself to approve your own ban.

Every suspension is an explicit, bounded, audited decision by a person (OD-25). Nothing in the
system suspends anyone automatically: strikes only rate-limit, and holds only hide.

## 6. Appeals

- **"I was refused as under 18 and I'm not."** Meet stays shut to an account that gave an under-18
  date, and after 30 days (`meet.retention.age_refusal_retry_days`) it may check in once more by
  itself. No phone is barred, so nobody else is affected. Somebody who cannot wait writes to
  support with government ID; support passes the ticket to a `super_admin`, who checks the ID and,
  if it shows 18 or over, uses `admin_meet_correct_birth_date` with an evidence note. Never correct
  a date on the person's word, and never keep a copy of the ID outside the ticket.
- **Correcting a date to under 18 is a different thing.** It is what staff found on evidence, so
  the account has no second try and the phones it used are barred for 365 days. Only another
  correction lifts it.
- **"My photo was rejected."** Look the person up by account id: their summary lists the photos
  refused or taken down, each with its reason and who decided. Re-review once. A decided photo cannot
  be approved afterwards, so if it was a mistake ask them to add it again. If the reason was
  `underage_appearance`, the appeal goes through the ID route above, not a second photo look.
- **"I was suspended."** The same summary shows who suspended them, when, the note they left and the
  latest reports about the person. A different reviewer from the one who decided reads those and
  either upholds or lifts it, with a note. A `meet_moderator` can lift only their own (section 5), so
  that is a `super_admin`.

## 7. The contact filter's false positives, monthly

The filter blocks before delivery (OD-40), so innocent messages are refused. Once a month:

1. Count `meet_safety_events` by `kind` and `rule_keys` for the month. **Rule keys only: the table
   holds no message content, and nobody reads messages for this.**
2. Compare with the previous month and with the accepted false positives in
   `contracts/v1/fixtures/meet/contact_filter_cases.json`.
3. A rule whose count jumps, or a pattern support tickets keep naming ("I can't send my house
   number"), goes to Claude Code as a proposed rule change with a new test vector.
4. Restricted-term changes go through counsel (OD-24, OD-50); number-word changes through native
   speakers (OD-50).

## 8. Testers and rollout

1. Add testers with `admin_meet_set_tester` (super_admin, MFA, with a note).
2. Open Meet to them alone. `meet.v5` goes on and keeps its payload `{"testers_only": true}`, and so do
   its six parts, all of them **for every country at once**: a row for one country leaves the others
   out, and RB-08's checklist refuses it. In the console that is the button of each of the seven
   switches, signed by a second super admin. With one super admin, in the SQL editor:

   ```sql
   UPDATE public.feature_flags SET enabled = true
   WHERE country_code IS NULL
     AND ((key = 'meet.v5' AND payload = '{"testers_only": true}')
          OR key IN ('meet.discovery', 'meet.nearby', 'meet.chat', 'meet.statuses', 'meet.games',
                     'meet.photo_verification'));
   -- 'meet.tag_along' is not one of them: it stays off and is opened separately, later.
   ```

   It must answer `UPDATE 7`. The readiness guard allows this before the checklist is complete.
   **On production since 2026-12-23, 16:43 UTC:** two testers, the store reviewers' account and the
   owner's (OD-94), and the seven switches on. The website's Meet page opens for the reviewers'
   account.
3. The owner completes the m1 readiness items in the console (*Opening checklist*): Play's Restrict
   Minor Access, Child Safety Standards, content rating, Data safety and listing; the child safety and
   guidelines pages and `childsafety@suskiierrand.com` live; **the Supabase plan upgrade and working
   daily backups** (OD-53); and OD-37, OD-38 and OD-42, whose legal risk the owner accepted on
   2026-12-03 without waiting for counsel (ADR-0033). Three more tick themselves: the reviewers
   (automatic approval of photos counts), the automatic holds, and one super admin or moderator with a
   second factor.
   **On production the list is complete since 2026-12-23, 18:17 UTC**, each tick with a note of what was
   looked at. Play shows no child safety form for our category (Lifestyle). The other four Play items are
   approved by Google and come into force with *Publish*.
4. Only then open it to everybody, in one step (OD-82): RB-08, *Opening Suskii Meet to everyone*, item
   7. Afterwards watch the SLA breaches, reports per 1,000 active profiles (section 1) and the
   filter's false positives (section 7) every day. If reviews fall behind, the brake is a lower
   `rollout_pct`, or `meet.v5` back to testers-only. Neither is ever refused, even while a
   readiness item has lapsed (the staffing item lapses by itself when a moderator is disabled or
   loses their second factor); only a change that admits somebody new waits for the checklist.
5. **To stop Meet:** disable `meet.v5` (RB-13). The guard never refuses a disable.
6. **What closes Meet without anybody touching `meet.v5`** (`private.meet_country_ready`). Each of
   these takes it away from everybody in a country at once, back to meet-ups alone, and nothing
   pages:
   - `meet.photos.auto_approve` switched off there while fewer than two `meet_moderator` accounts
     have a second factor. Staff first, then switch it off;
   - `meet.guidelines_version` raised before that version has a published `legal_documents` row for
     the country. Publish the rows first;
   - the published child-safety row for the country removed or dated in the future.

   `select code, private.meet_country_ready(code) from public.countries where status <> 'disabled';`
   answers `t` for every country where Meet can be open. A country opened later (RB-08) with its two
   Meet pages and automatic approval in place gets Meet the same moment, because `meet.v5` is global.

## 9. The 1.4.0 inbox note

Meet pushes go only to devices on 1.5.0 or later. But a Meet user who also has 1.4.0 installed
somewhere still gets the inbox row, and 1.4.0 may show the unknown title key raw ("notifMeet…").
That is cosmetic, affects Meet users only, and was accepted in the design (§2.8). When verifying a
release, check it on a 1.4.0 install once and note the result here; do not "fix" it by sending Meet
pushes to older versions.

## 10. In the console

**Meet safety** in the console (added 2026-12-22) is where the work of sections 2 to 6 is done, and
steps 1 and 3 of section 8. `super_admin` and `meet_moderator` have the tabs Reports, Review, Content
waiting and Suspensions; Opening checklist and Testers are a `super_admin`'s. Reports about errands
and meet-ups have a page of their own, described last. Everything opened or decided on either page is
written to the audit log.

### Reports and Review (sections 3 and 4)

**Reports** has four lists: Open, Taken, Escalated and Closed. Child safety and under 18 are always
on top and marked *Urgent*; the rest come by the time they are due. Taken and Escalated also say who
took each one. The list on the screen reads itself again every minute.

**Review** opens when you press a report. It shows what was reported as it was saved at the time,
the reporter's words, and the person as they are now: country, age, hold, earlier reports and what became of
them, pauses and suspensions. For child safety and under 18 it also shows their whole profile as it
is now, because one message does not show how old somebody is. Pictures stay closed until
**Show pictures**, and close by themselves after five minutes.

| To do this | Press | What happens to the report |
|---|---|---|
| Start on it | **Take it** | Moves to Taken. No code is asked for, so an alarm can be answered at once |
| Section 3, an adult or a false report | **Dismiss**, with a note | Closed, and its hold ends: other people see the profile again, unless they are suspended or something else still hides it |
| Section 3, a probable minor, and section 4 step 4 | **Open them in Suspensions**, then **Suspend** there, as in *Ask for a permanent ban* below | **Stays open**, so its evidence is kept. **Suspend** on the report itself also takes them off Meet at once, but asks for no permanent ban |
| Take the reported content down | **Remove the content** | An urgent one stays open. Any other is closed, unless you tick *Keep the report open* to warn, pause or suspend them as well |
| Uphold any other report | **Warn**, **Pause messages for 72 hours** or **Suspend** | Closed. The content itself stays as it is, so remove it first if it should go. An urgent one never offers the first two: they would close it, and nobody warns the subject of a child-safety report |
| Asking for money or gifts | **Suspend** for 30 days or more, **Dismiss** or **Escalate** | A super admin's suspension closes it. A moderator's 30 days are too short for that, so it goes to a super admin, who suspends them again for 31 days or more to close it. About a Tag along the same reason can be said of a friendly offer, such as to pay somebody's ticket: then **Remove the content** is enough, which takes it down, closes the report and suspends nobody |
| Hand it to a super admin | **Escalate**, with a note | Only a super admin can decide it after that |
| Section 4, when only the waiting is left | **Escalate**, with a note | Stays open, so its evidence is kept, but its alarm stops: speak to a super admin first |
| Section 4, when every step is done | **Close the report** | Closed, and the reported content comes down if it is still up. Its evidence is deleted after 90 days, and its hold ends: a person who is not suspended can be seen again, unless something else still hides them |
| A report that names nobody | **Dismiss**, with a note that says what you did | Closed. There is no other way to end one |

- Every decision except **Take it** asks for the six-digit code when the last one is older than five
  minutes.
- A suspension ends the person's matches for good, cancels the meet-ups they host and also closes Meet
  on the phones they use. Lifting it brings back neither the matches nor the meet-ups.
- A report marked *From the Reports page* is about the host of a meet-up that staff took down there. It
  has the copy of the meet-up and the words of the people whose reports were upheld. There is nothing
  left to remove, so what is decided is about the host (section 3).
- What a super admin writes when they decide an escalated report is added under the moderator's note.
- Nobody decides a report they sent or one that is about them.
- *"They are suspended, but the report is still open"* means that the second of two calls did not go
  through. Press what it names, **Close the report** or **Escalate**. Do not suspend them again.
- The report number at the top is what NCMEC, the owner and counsel are given. It has its own copy
  button. Copy nothing else.

### Content waiting (section 2)

Photos, photo statuses and words that wait for a person, and people whom a count brought there.
Somebody who may be under 18 comes first, then what Google's check flagged, then the rest. The
number on the tab is how many wait. Content that somebody reported is only counted there: decide it
from its report, which closes both.

| To do this | Press | What happens |
|---|---|---|
| Look at a photo | **Show the picture** | It closes by itself after five minutes. The small copy may show what the large one does not, so look at both |
| Let it through | **Allow** | Others see it from then on, or go on seeing it: the page says which. After words that sounded like a child they can see the profile as it is now, so read that first |
| Refuse it | **Remove**. A photo needs one of section 2's reasons | It comes down, or nobody else ever sees it. The person hears that it was not approved, and not why |
| Somebody in a photo may be under 18 | **Remove**, with that reason | Their whole profile is hidden at once and an urgent report opens in Reports. Decide that one next (section 3) |
| Words that sound like somebody under 18 | **Open them in Suspensions** and suspend them first, as in *Ask for a permanent ban* below, then **Remove** | A bio or an answer hides the person until you decide it. **Allow** and **Remove** both end that, so only the suspension keeps them off Meet |
| A person whom a count brought there | **Nothing is wrong** or **It is dealt with** | It only leaves the list. What should happen to them is done in Suspensions |

### Suspensions (sections 5 and 6)

Look somebody up by their account number, or press **Open them in Suspensions** on a report or on
what is waiting. From the **Directory**, a super admin opens the person under Users and presses **Open
them in Meet safety**; the button is there when the person has a Meet profile, or was refused one for
their age. The account number stands above it, for everybody who may open the Directory.

| To do this | Press | What happens |
|---|---|---|
| Suspend somebody there is no report about | **Suspend**, with a note | As from a report. An open report about them stays open |
| Ask for a permanent ban, as either role | **Suspend**, for child safety, under 18 or coming back after a ban, and as the length *For good* | They are off Meet at once, for 365 days if a super admin asked and for 30 if a moderator did. The ban waits until a super admin other than the person who asked signs it |
| Sign one (`super_admin`) | The tab says how many wait for you. Open it, read what happened, **Sign the permanent ban** | It has no end date any more. It can still be signed when the suspension has ended: Meet then closes for them again, and the meet-ups they host are cancelled |
| Answer *"I was suspended"* | **Lift it**, with a note, or leave it | Meet opens for them again, unless another suspension still runs. Somebody other than who decided it reads the appeal |
| Answer *"I was refused as under 18"* | **Correct the birth date** (`super_admin`), only after seeing the ID | The page says how old the date makes them, and what follows, before anything is saved. Write what kind of document it was, never its number |
| Answer *"My photo was rejected"* | Read *Photos we refused* | Look at it once more. It cannot be allowed afterwards, so if it was a mistake ask them to add it again |

### Opening checklist and Testers (section 8)

- **Opening checklist** says on top what is still missing to open Meet to everybody and to sell plans
  in it. Each line says what it means and where to check it. **Tick it** only after checking it
  yourself, and write what you looked at. What the system finds out by itself has nothing to press.
- A complete list opens nothing by itself. That is step 4 of section 8.
- **Testers** lists who may use Meet while it is closed to everybody else. **Add a tester** asks for an
  account number, which is on the person's page in the Directory. Nobody is told that they were added
  or taken off.

### Reports about errands and meet-ups (section 1)

**Reports** in the menu is for `support_agent`, `country_admin` and `super_admin`, in their countries.

- **Reported by people** has child safety on top, marked *Urgent*, then what is due soonest, and at the
  end what waits for a super admin. Every report about the same meet-up is one line, and they are
  decided together.
- **Found by our filter** has the errands, chat messages, ratings and meet-ups our filter found
  something in. People can read all of it while it waits.

| To do this | Press | What happens |
|---|---|---|
| Start on a report | **Take it** | Nobody else starts on it, and the page says who has it. For child safety the alarm stops, and comes back two hours after the report came in |
| Two or more reports about a child on one meet-up | **Take it**, once for each | Each is read and taken by itself. Until the last one is, there is nothing else to press |
| Take down what was reported or found | **Remove** | The page says what that does before you press it: a meet-up is cancelled and the people going are told, an errand somebody has agreed to do goes on. Whoever wrote it hears that there is something new in the app, and not what or why |
| Close a report with nothing to take down | **Mark as dealt with**, with a note on what you did | Closed. This is also for a meet-up that staff took down before, or that went when its host deleted their account |
| Close a report with nothing wrong | **Dismiss**, with a note | Closed. The person it was about never hears of it |
| Hand a report to a super admin | **Escalate** | It stays open, at the end of the list, and only a super admin can close it. Its alarm stops. It takes no note, so speak to them, with the report number only |
| Let through what the filter found | **Allow** | It stays where it is |

- Every decision except **Take it** asks for the six-digit code when the last one is older than five
  minutes.
- An urgent report says on top what to do and in which order: section 4, as far as the person who reads
  it can do it.
- **About a child, on a meet-up:** **Remove**, or **Mark as dealt with** when it is down already. An
  urgent report about its host then opens in **Meet safety**, and its alarm rings until a super admin
  or a Meet moderator takes it. If one of them decided it here, it is theirs already and under Taken.
  Until that report is closed the host stays hidden, and can neither host nor join a meet-up.
- **About a child, on an errand:** if the two of them had that errand together, the person's Meet profile
  is hidden already. Nothing opens in Meet safety by itself, so support tells a super admin at once, and
  presses **Escalate** when they have answered. The super admin suspends the person, reports it to
  NCMEC, tells the owner, and only then presses **Mark as dealt with**: closing the report shows the
  profile again unless the person is suspended.
- If no super admin answers, leave the report taken and keep trying. Its alarm comes back when its two
  hours are over.
- *"Another report about a child came in"* means that somebody reported the same meet-up while you were
  deciding, and nothing is decided yet. Read that one, take it, and decide again.
- This page suspends nobody. Copy the account number: a super admin finds the person by it, under
  Suspensions to take them off Meet, and in the Directory to suspend a provider from errands.
- Nobody decides a report they sent, and nobody sees one about themselves.

## After an incident

- Timeline within 24 hours (RB-01), held privately for child-safety cases.
- A rule or checklist that let something through gets a new test vector or a new checklist line.
- Correct this runbook where it was wrong, and record the rehearsal in the header.
