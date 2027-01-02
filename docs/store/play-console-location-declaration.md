# Play Console: precise location declaration

| | |
|---|---|
| Owner | Claude Code (answers); the owner submits them in Play Console |
| Date | 2026-12-18 |
| For | `com.suskiierrands.app`, every release from 1.5.0 (version code 35) |
| Deadline | **27 January 2027**, the effective date in Google's policy preview and deadlines table `[V]`. The owner saw 28 January in a notice, probably a time-zone difference: submit before the 27th |
| Related | [play-data-safety.md](play-data-safety.md); [play-console-meet-declarations.md](play-console-meet-declarations.md); `AndroidManifest.xml`; `lib/app/device_location.dart`; OD-27 |
| Status | **Draft answers, form not yet open.** On 2026-12-18 the organisation account's Play Console had no declaration to fill in for this app: App content showed nothing needing attention, and Policy status showed no issues at app or account level. Fill it in when it appears under App content. The account holder is responsible for what Play Console says (RB-15). The console's question wording has not been seen yet: answer each question by the facts below, not by matching words. On 2 January 2027 there was still nothing to fill in under App content. Google's preview names apps that target Android 17 (API 37), and Suskii targets API 36, so the form may only appear when the target is raised. Look again when build 41 is uploaded, and once more before 27 January |

## What Google now asks

From late January 2027, an app that requests `ACCESS_FINE_LOCATION` has to submit a Play Console
declaration saying why approximate location, or Android's new location button, does not meet its
needs. One-off or occasional location requests are expected to use the location button `[S]`.
Sources: [heise](https://www.heise.de/en/news/Google-will-require-Android-apps-to-justify-location-access-starting-in-January-11529128.html),
[Dataconomy](https://dataconomy.com/2026/11/18/google-to-require-android-apps-to-justify-precise-location/).
Google's own policy preview confirms it `[V]`: effective 27 January 2027, apps targeting Android 17
(API 37) must use the location button for one-time or infrequent requests, and an app that uses
`ACCESS_FINE_LOCATION` must submit a Play Console declaration explaining why approximate location or
the location button is not enough.
Sources, read 2026-12-18: [policy preview](https://support.google.com/googleplay/android-developer/answer/16909972#location-permissions),
[deadlines table](https://support.google.com/googleplay/android-developer/table/12921780) (announced 2026-04-15).

## What the app asks for (from the code, 2026-12-18)

| Permission | Requested | Notes |
|---|---|---|
| `ACCESS_FINE_LOCATION` | Yes | Foreground only, asked at the moment of use |
| `ACCESS_COARSE_LOCATION` | Yes | Requested alongside fine, as Android requires |
| `ACCESS_BACKGROUND_LOCATION` | **No** | CI refuses any build that adds it (`mobile-native.yaml`) |
| `FOREGROUND_SERVICE_LOCATION` | **No** | Removed from the merged manifest; the app never tracks with the app closed (OD-27) |

`targetSdk` is 36.

## Answers

**Does the app need precise location?** Yes.

**Core feature that needs it:** Suskii is an errands and delivery marketplace. A provider
(courier, shopper or handyman) travels to a customer's pickup point and delivers to their
destination. Precise location is used only while the provider is doing a job the customer has
paid for, and only while the app is open:

1. **Arrival at the pickup point.** The app marks a provider as "arrived" only when they are
   within 150 metres of the pickup point (`job_arrival_geofence_m`, default 150). The customer is
   told the provider has arrived, and the handover PIN depends on it. Approximate location is
   accurate to about a kilometre or more, so it cannot tell whether a provider is at the right
   gate or several streets away.
2. **Live tracking during a job.** While a job is in progress and the provider has the job open,
   the app sends the provider's position every 20 metres so the customer can follow the delivery
   on a map. Approximate positions would show a courier jumping between neighbourhoods.
3. **Proof of completion.** The delivery photo and receipt are stamped with where they were taken,
   so a dispute can check the goods were handed over at the destination.

**Why the location button is not enough:** the location button gives one position at a tap.
Arrival and tracking need a continuous position while the job is open, so a button does not fit
them. **One-off uses** — a customer tapping "Use my location" to fill a pickup or home address —
are the kind Google expects to move to the location button. Plan to move them when the app
targets Android 17 (see *Follow-up*).

**Background location:** none. The app never reads location while closed or in the background.

**Who sees it:** the customer of the job sees the provider's position while the job is active. A
dispute officer can see the trail only when a dispute names the job. Positions are deleted after
the retention period (`location_retention_days`). Suskii Meet keeps a cell about 1 km across, a square about 5 km
across and the nearest city, never an exact point; other members see a distance in whole
kilometres, never under 1 km (`20261206170000_meet_explore.sql`).

**Demo video** (if asked): record on the staging app, with the provider and customer on two phones:
accept a job, tap "On my way", the customer's map moving, "Arrived" accepted near the pickup, and
refused when far from it.

## Follow-up for the app (not needed for the declaration)

- When `targetSdk` moves to 37 (Android 17), switch the one-off "Use my location" taps in the
  request form and address setup to the location button, and ask for approximate location there.
- Suskii Meet could ask for approximate location only, since it stores a 5 km area.

Both are Kimi's code (`lib/app/device_location.dart`, `address_setup_page.dart`, Meet location
prompts) and are filed in `HANDOFF.md`.
