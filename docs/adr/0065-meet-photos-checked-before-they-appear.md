# ADR-0065: Meet photos are checked by Google before anybody sees them

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-22 |
| Deciders | The owner: photos do not wait for staff (2026-12-01), and Google Cloud Vision SafeSearch scans every photo with people behind it (2026-12-15). Claude Code: the limits (`[A]`), and that a photo which could not be checked waits for a person |
| Supersedes | The half of [ADR-0031](0031-meet-public-photos-auto-approved.md) that approved a photo at once with nothing having looked at it. The rest of ADR-0031 stands: the switch `meet.photos.auto_approve`, the automatic holds, the safety alarm and the readiness rules |
| Related | [ADR-0024](0024-concierge-as-an-edge-function.md) (the Google account this reuses), [ADR-0048](0048-wave-1-countries-open-on-rwandas-terms.md) (the wave-1 countries), OD-41, OD-42, RB-17 section 2, migration `20261222140000_meet_photo_check`, pgTAP 160, `supabase/functions/_shared/google/safe_search.ts`, `supabase/functions/meet-media-worker` |

## Context

ADR-0031 made a photo appear as soon as the media worker had processed it, in Nigeria and Rwanda and
later in the wave-1 countries. The worker checks the file: that it is a real picture of a supported
size, that its hidden data is gone, and that the same file is not on another profile. It cannot tell
what the picture shows, so the first to look at a photo was whoever came across it.

On 2026-12-15 the owner decided how Meet goes public: "Meet photos: Google Cloud Vision SafeSearch
auto-scan + human review". The audit of 2026-12-20 found it was not built. It has to hold together
with the decision of 2026-12-01 that no photo waits for staff.

What Google says about the service, read on 2026-12-22 under
`docs.cloud.google.com/vision/docs` and `cloud.google.com/vision/pricing`:

- SafeSearch rates a picture in five categories (adult, spoof, medical, violence, racy), each from
  `VERY_UNLIKELY` to `VERY_LIKELY`, or `UNKNOWN` [V: `detecting-safe-search`,
  `reference/rest/v1/AnnotateImageResponse`].
- A picture sent for an immediate answer is processed in memory and not stored, and is not used for
  training. The time and size of a request are logged for a while. The Cloud Data Processing Addendum
  covers the service [V: `data-usage`].
- It costs nothing for the first 1,000 units a month and 1.50 US dollars per 1,000 after that. One
  category check of one picture is one unit [V: pricing].
- `eu` is a location the method can be called in [V: `reference/rest/v1/images/annotate`]. Whether a
  SafeSearch request is then processed only in the EU is **not established**: the page that promises
  it says that this "currently only applies to the OCR feature" [V: `ocr`].
- Pictures under 640 x 480 may be judged less accurately [V: `supported-files`]. The app's small copy
  is 320 x 400.

## Decision

1. **Every profile photo and photo status goes to SafeSearch before it is stored where another
   member could see it.** `meet-media-worker` asks about what people will see: the photo after its
   hidden data is removed, and the small copy shown in lists, which the app uploads as a file of its
   own.
2. **The database decides what the answer means, not the worker.** The setting `meet.photos.scan_hold`
   gives, for each watched category, the level from which a photo is held:

   | Category | Held from | |
   |---|---|---|
   | `adult` | `POSSIBLE` | The strictest: nudity is what the check is for |
   | `violence` | `LIKELY` | |
   | `racy` | `VERY_LIKELY` | Swimwear and evening wear are ordinary on a dating profile |

   The levels are Claude Code's choice `[A]`, to be corrected from what staff see in the queue. A
   country can have its own. `spoof` and `medical` are recorded and not watched.
3. **Clean** (every watched category of both pictures below its level): the photo appears at once
   where automatic approval is on, with no person involved, recorded as the system's decision.
   **Anything else waits for a person**, and until then nobody but its owner and staff can see it.
4. **"Could not be checked" is never "clean".** When Google is slow, down or answers something we
   cannot read, the worker asks up to four times over about three minutes. Trouble in Storage, or a
   run that had no time left for the photo, is not one of the four. A missing key or a refusal is not
   asked again. After that, and when a watched category comes back `UNKNOWN`, the photo waits
   for a person. A setting that cannot be read falls back to the levels above.
5. **The case says why it waits**: `"scan": "flagged"` with the categories, or
   `"scan": "unavailable"` with a short reason. When Google can rate only one of the two pictures,
   what it says of that one still counts: found there, the photo is flagged, with the reason beside
   it; found nothing, the photo is unchecked. Flagged photos come before unchecked ones in the queue,
   and child safety and reports before both.
6. **The member is told "In review" and nothing else.** Google's answer is kept on the photo's row,
   which no API role can read, and goes with it; the audit row of an automatic approval says only that
   the check found nothing. Nothing a member can call returns it, their data export included.
7. **It uses the account Ask Suskii already has** (`VERTEX_SERVICE_ACCOUNT_JSON`), with a token that
   can call Cloud Vision and nothing else. There is no new key to keep.

Automatic approval stays the switch it was. Off for a country, a person looks at every photo there,
whatever Google said. Text, holds and reports are unchanged. An exact copy is flagged as before, and
now also when two accounts' copies are reported in the same moment, because the worker handles
several photos at a time.

## What it does not do

- **It does not judge anybody's age.** The controls for that stay the 18+ gate, member reports and
  the holds they place (ADR-0031), and the reviewer (RB-17).
- **It does not compare photos with known abuse images.** That needs a separate service and is still
  open.
- It does not recognise people, read a phone number in a picture, or notice a stolen photo beyond an
  exact copy.
- It is a machine's guess. It will hold some harmless photos and miss some it should have held, so
  reports and holds matter as much as before.
- Photos approved before it stay as they are, and nothing goes back over them.
- Errand photos, chat photos and proofs are not sent to Google by this.

## Consequences

- **Somebody has to look at the photo queue every day**, in every country, and needs a page to do it
  on. ADR-0031 left the queue empty in Nigeria and Rwanda; now flagged and unchecked photos wait there.
- **The check has to work before production depends on it.** With the Cloud Vision API switched off or
  the key missing, every photo waits for a person. That is the safe side, but new members would not
  appear. RB-17 says how to prove the check with one photo, and how to read each failure.
- **Nothing pages anybody when the check stops working.** The photos wait, safely, and
  `meet_moderation_sla` warns after 12 hours. Until there is an alarm for it, RB-17's query is how to
  know.
- **What leaves our servers:** the two pictures, without their hidden data, and nothing else. No name,
  account, profile id or file name goes with them. Google handles them under its Cloud Data Processing
  Addendum. The EU address is used; see above for what that does and does not establish.
- **Cost:** two units a photo, so about 500 photos a month are free and the next 1,000 cost 3 US
  dollars. The worker takes at most ten photos a minute, which caps a day at about 43 US dollars
  however many are uploaded.
- **Time:** a photo appears one Google call later than before, usually a few seconds. When Google fails
  first and answers when asked again, it is one to three minutes.
- An older worker on the new database (the minutes of a deploy, or a rollback of the functions) sends
  no answer, and its photos wait for a person. A new worker on a database without the migration is
  refused, which is why the database is deployed first (RB-14).

## Alternatives considered

| Option | Why not |
|---|---|
| Publish first and take down what the check finds afterwards | Somebody would see it in between. The check takes seconds |
| Let a photo through when Google does not answer | An outage, or a switched-off API, would quietly bring back what this replaces |
| Let the worker decide and tell the database "approve" or "hold" | Every change of a limit would be a deploy, and an old or broken worker could publish photos. In the database the limits are one row, and a missing answer holds |
| Ask a Gemini model on Vertex AI | Its answer is text to be interpreted, and the SafeSearch levels are what the owner chose |
