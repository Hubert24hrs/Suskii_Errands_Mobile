# ADR-0059: A new job beeps and vibrates on the phone of every provider it reaches

| | |
|---|---|
| Status | Accepted; the words in decision 4 superseded by ADR-0078 (2026-12-31) |
| Date | 2026-12-19 |
| Deciders | The owner, 2026-12-19: that a job alert beeps and vibrates, and that it reaches every provider the job reaches, online or offline. Claude Code: how |
| Supersedes | Nothing. Restates `private.notify` (from `20260921120600`) whole, to add one key to the event it writes |
| Related | ADR-0022 (the nearest providers first), `20261210190000_pick_and_negotiate.sql` (several providers bid, the customer picks), PRD SH-16 and SH-17, RB-15, `20261219160000_job_alert_push.sql`, test 135 |

## Context

The owner, 2026-12-19, wants "a beep/alarm that vibrates on service providers phone or gadget once
theres a job alert". Until now a new job reached a provider as a push like any other:

- `request_matched` is not job-critical (`private.notification_is_urgent`), so FCM sent it at normal
  priority, which Android may hold back while the phone dozes.
- It carried no channel, so Android showed it on FCM's fallback channel, with the phone's default
  sound.
- With the app open, nothing appeared at all. FCM shows nothing in the foreground, and the app had
  no handler.

Since 2026-12-10 several providers bid on the same request and the customer picks one. A provider
who notices late loses the job to one who noticed first.

## Decision

1. **Who.** Every provider a `request_matched` notification goes to: `private.fan_out_request` and
   the reopen path, unchanged. **The owner chose all of them, online or offline, on 2026-12-19.**
   - Claude Code asked: "Should offline providers get the loud alarm too, or only online ones?"
   - The owner answered "YES" (all of them). Online-only was offered and declined.
   - This matches the owner's original request and their 2026-12-10 rule for new requests: "notify
     all, online or not".

2. **The decision is made once, by the database, and travels on the event.**
   - `private.notification_alert(user, kind)` returns `'job'` for `request_matched` and NULL for
     every other kind.
   - `private.notify` adds `alert: "job"` to the `notification.created` event, and only when push
     is among the channels it already decided.
   - The notifications worker and the FCM sender re-decide nothing, as with `channels` and `urgent`.
     A push without the mark is an ordinary push whatever its kind, and the app reads the same mark.
   - Narrowing it later (online providers only, or a per-provider mute) is a change to that one
     function. Its unused `user` argument is there for that.

3. **Who is told, and when, does not change.**
   - Quiet hours and a provider's own "push off" still take the push away. With no push there is
     nothing to ring.
   - Making `request_matched` urgent would have rung through quiet hours as well, and nobody asked
     for that.
   - The inbox row is written whatever the push does.
   - Every other kind's event is byte-identical: the key is added, never set to null.

4. **The lock screen still learns nothing (SH-17).** The visible text stays the brand and the
   generic line. A push is read by whoever is holding the phone and kept in the vendor's logs. The
   loudness is the signal; what the job is, and where, is fetched in the app.

5. **The push.** A job alert goes at `android.priority: "high"`, so it wakes a dozing phone, with an
   `android.notification` block:
   - `channel_id: "job_alerts"` and `sound: "job_alert"` (a file in `res/raw`);
   - `notification_priority: "PRIORITY_MAX"`;
   - `default_vibrate_timings: false`, with `vibrate_timings` 0 / 0.6 / 0.2 / 0.6 / 0.2 / 0.6 s.

   Each field was checked against the FCM v1 reference
   ([projects.messages](https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages),
   read 2026-12-19) [V]. Two notes from it:
   - On Android 8 and later, the channel's own importance, sound and vibration win, and these fields
     only drive Android 7 (the app supports API 24).
   - A `channel_id` the app has not created yet falls back to the manifest's default channel.

   Every other push is byte-identical, tested against strings captured from the sender before this
   change.

6. **The app** (`lib/app/job_alerts.dart`):
   - **The channel.** At every start with push configured, the app creates `job_alerts` ("Job
     alerts", "New jobs near you"): maximum importance, the `job_alert` sound, the same vibration
     pattern, lights.
   - **With the app open.** FCM shows nothing then, so the app shows the alert itself, on the same
     channel and with the same generic text (`flutter_local_notifications` 22.3.3, pinned). A tap
     returns the push's own ids and link, and goes through `routeForPushLink` like a tapped push:
     today that opens the provider feed, where the provider bids.
   - **Permission.** Android 13's notification permission is unchanged. `firebase_messaging` asks
     for it once, after the first sign-in, and local notifications use the same permission.

7. **The sound is original.** `tool/sounds/generate_job_alert_tone.py` synthesises it from two sine
   waves, so no recording or licence is involved:
   - three beeps, each 300 ms at 880 Hz rising to 300 ms at 1320 Hz, 200 ms apart, 2.2 s in all;
   - the beeps sound in the same windows as the vibration;
   - peak −3 dBFS, with 10 ms fades.

   `res/raw/keep.xml` keeps the file through resource shrinking, which would otherwise drop a
   resource that only Dart and the server name.

8. **Android only.** iOS push is not wired: there is no APNs key (RB-15), and the FCM sender sends
   to Android tokens alone.

## Consequences

- **The channel cannot be changed once created.** It belongs to the user, who can change or silence
  it in the phone's settings. A different sound or pattern needs a new id (`job_alerts_v2`) as
  well as a new file.
- **Until the updated app has been opened once, the channel does not exist.** A job alert then
  arrives on FCM's fallback channel with the default sound: no worse than before.
- **The backend can ship before the app.** An older app has neither the channel nor the sound, so
  for it a job alert is an ordinary push on the fallback channel, at high priority. It arrives
  sooner, and changes nothing else.
- **The sound uses the notification stream.** On silent, the phone vibrates (if vibration is
  allowed) but does not beep, and Do Not Disturb holds it like any notification. Ringing through
  silent mode or Do Not Disturb would be a separate decision for the owner, and is not taken here.
- **It sounds once per job**, not on repeat until somebody answers.
- **Every install gets the channel, customers included.** It never fires for a customer.
- **The Android build changes.** It gains core-library desugaring (the plugin requires it) and the
  normal permission `VIBRATE`, merged from the plugin. That is not a runtime permission, and it is
  not on `mobile-native.yaml`'s deny-list. RB-15's permission table lists it.
- **The plugin stays on 22.x until the app's Android toolchain moves.** 23.0.0 raised the plugin's
  `compileSdk` to 37 (and AGP to 9.1.1), and its `androidx.core` 1.19.0 needs 37 as well. The app
  compiles against 36 on AGP 9.1.0, whose recommended maximum is 36, so a release build with 23.x
  fails Gradle's AAR metadata check. 22.3.3 is the last release on `compileSdk` 36. Upgrading is a
  change to AGP and `compileSdk` first, then the plugin.

## Not built

- Ringing on iPhones, which waits for APNs.
- A setting to turn the alert down in the app. The phone's own channel settings already do that.
