# RB-13 — A feature must be switched off now, or users forced onto a new app version

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | Used inside SEV1–SEV3 incidents (RB-01) |
| Last rehearsed | **2026-10-26 on staging**: the break-glass upserts below (a flag off globally and per country, a forced update), verified through `get_bootstrap()` and `audit.log`, then backed out (rehearsal record); first rehearsed locally 2026-10-13. The console's four-eyes path is exercised on every CI run by the admin console end-to-end suite. Not rehearsed: a real device picking the change up at its next bootstrap, which needs a build pointed at staging |
| Related | ERD §1 (`feature_flags`, `remote_config`); `get_bootstrap()`; PRD SH-35, AD-22; ai-design §6.5; RB-01, RB-10, RB-14 |

**Read this first: what a switch does on a device.** From app 1.6.0, and on the website released with
it, five switches hide what they name: `promos`, `referrals`, `trip_share`, `concierge.text` and, from
1.7, `kyc.id_details` (*Known switches* below). Each stays hidden until the server has said that it is
on, so a phone or a page that gets no answer shows none of them. The app asks when it starts, and again when somebody
signs in or out or changes country, so a phone left open can go on showing the feature for a while.
The website asks on every page that uses one. App 1.5.0 and older hide nothing.

**Ask Suskii reads none of these switches.** Its facts say in words what is there
(`supabase/functions/concierge/knowledge.ts`). A switch that is going to stay changed needs its facts
changed with the next server deploy. *Share live trip* went on in production on 24 December 2026, and Ask
Suskii went on saying that it was not there yet.

Three switches change nothing on any device yet: `concierge.voice`, `calls.pstn_fallback` and
`kyc.verification_entry`. **Nor does raising `min_supported_app_version`**: the app and the website
receive it, and no build compares it with its own version (HANDOFF part 19, X.2). What does make the app
ask for the update is `get_bootstrap` answering `ERR_FORCE_UPDATE_REQUIRED` (RB-08, *The backends*).
**That is for a backend that is being retired, never for the one people use:** it turns away every
version, the newest one and the website included. From 1.6.1 it opens the page *Update Suskii* at once, with
a button to Google Play. 1.5.0 and 1.6.0 say "Please update the app to continue" after about 45 seconds,
with *Retry* as the only button.

So a bad release is stopped by halting its rollout in the store (RB-15). A feature that has to stop on
every phone at once is stopped on the server: `concierge.text`, `meet.v5` and the switches of Meet's
parts are enforced there. For anything else, turn off what the feature calls.

**2026-12-15: the direct-to-in-app cut-over needs a forced update, and there is none yet** (ADR-0051).
Re-checked on the `feat/remove-direct-payment` branch: both clients parse `min_supported_app_version`
out of bootstrap, but no screen in `apps/mobile` or `apps/web-customer` acts on it. Build 35, the one
live on Play, cannot pay in the app, and no build before that change can file a goods receipt, so after
the cut-over their users must update. Raising the minimum version (step 3 below) is part of RB-08
*Cut-over from direct to in-app*. It does nothing on a phone until a build that compares the number with
its own version (PRD SH-35, HANDOFF part 19 X.2) is in users' hands. Ship that in a build **before**
the cut-over release if the cut-over is to rely on it. Until then: a store update, a push or email,
and support. The same switch later retires the four `jobs` direct columns (ADR-0051 D1). Their
contract migration may run only once `min_supported_app_version` is above every build that selects
them. Not rehearsed for this use.

## How the switches work

| Mechanism | Table | Reaches clients through | Takes effect |
|---|---|---|---|
| **Feature flag** (on/off, % rollout, per country) | `public.feature_flags` (`key`, `country_code` NULL = global, `enabled`, `rollout_pct`, `client_visible`) | `get_bootstrap()` → `feature_flags` | On the app's **next bootstrap**: when it next starts, or when somebody signs in or out or changes country. Coming back to an open app does not ask again. The website asks on every page that uses a switch. Server-side checks that read the flag take effect immediately |
| **Remote config** (values) | `public.remote_config` (`key`, `country_code`, `value`, `client_visible`) | `get_bootstrap()` → `remote_config`, `min_supported_app_version` | Same |
| **Forced update** | `remote_config` key `min_supported_app_version` = `{"android": "x.y.z", "ios": "x.y.z", "web": "x.y.z"}` | Bootstrap → blocking update screen (PRD SH-35). From 1.6.1 the app has the screen, and **no build compares the number yet** | Nothing changes on a device until one does |
| **Country off** | `public.countries.status` | Bootstrap countries list; Before User Created Hook refuses phone sign-ups for non-live/beta countries | Immediately for sign-ups; next bootstrap for apps |

A country row overrides the global row for the same key. Every change to these tables is written to the hash-chained `audit.log` by trigger, with the before and after values.

**Important limit:** a client flag only hides or disables a feature in the app. For anything involving money, safety or data exposure, the server must also refuse the action. Flags checked server-side are listed per feature as those features are built (Phases 3–7); until then, treat a client flag as a UX switch, not a security control.

## Known switches

| Key | Type | Effect when off | Used for |
|---|---|---|---|
| `concierge.text` | flag | **Enforced on the server** (2026-10-26): `concierge_start` refuses a new conversation with `ERR_FEATURE_UNAVAILABLE`, and a conversation already open answers every turn by handing off to the form. Works on every app build, flag reader or not. App 1.6.0 and later and the website also hide Ask Suskii's cards, buttons and page | AI outage, cost runaway, harmful output |
| `concierge.voice` | flag | Nothing: no build and no website reads it. Meant to hide the way into voice and leave the text | Voice vendor outage, cost, once there is a voice service |
| `voice_languages` | remote config, not a flag; every language `false` since `20261220140000` (`{"en": false}`) | Builds before 1.6.0 offer no voice Ask Suskii in that language, and go by this value alone. App 1.6.0 and later and the website offer no voice, whatever it says | Keep every language off until a real voice service exists (owner 2026-12-15: no voice demo). Turning one on today brings back the pretend voice session on builds before 1.6.0, whose only voice adapter is a mock. On 1.6.0 and later it does nothing until an app ships a real voice adapter |
| `promos` | flag, off since `20261220140000` | App 1.6.0 and later hide the Promos page on the profile, its route and the promo code box on the payment page, and the website hides the box. **Client-side only**: the server still takes a promo code (`preview_promo`, `start_payment`), and app builds before 1.6.0 show the page and the box whatever the flag says | On when a promotion runs (owner 2026-12-15: hidden until then) |
| `referrals` | flag, on since `20261222130600` (OD-85) | App 1.6.0 and later and the website hide *Invite friends* (called *Referrals* before build 39), the page with a person's own code, and the app hides the invite card on Meet's Events page; from build 39 both hide the field for a friend's code at sign-up too. **Client-side only**: the server refuses nothing, and app builds before 1.6.0 show the page whatever the flag says. It pays nobody: the rate is 0 in every country, and paying a reward is its own change with two signatures | Codes or invitation links are misused |
| `trip_share` | flag, on in production since 24 December 2026 (OD-93), off by migration `20261220170000` elsewhere | App 1.6.0 and later and the website hide the *Share live trip* buttons. **Client-side only**: `create_trip_share` does not read it, and gives no link while `trip_share_base_url` is unset | Links are misused, or the page they open is down. On again only while that page is live and `trip_share_base_url` points at it (RB-08, *Trip sharing*) |
| `meet.v5` | flag; its payload `{"testers_only": true}` lets in testers and nobody else, whatever the percentage | **Enforced on the server.** Meet's functions answer `ERR_FEATURE_UNAVAILABLE`, and the app shows only meet-ups. It deletes nothing: likes, matches and chats are there when it goes on again | Close all of Meet at once. Opening it is RB-08, *Opening Suskii Meet to everyone*; what else closes it is RB-17 section 8 |
| `meet.discovery`, `meet.nearby`, `meet.chat`, `meet.statuses`, `meet.games`, `meet.photo_verification` | flags; each also needs `meet.v5` | **Enforced on the server**, that one part of Meet only | One part is misused or broken and the rest can stay |
| `meet.vip` | flag; no row until it is first switched on | The page that sells plans is hidden. A plan somebody has bought goes on (RB-20) | Problems with the store or with prices |
| `calls.pstn_fallback` | flag | Nothing: no build and no website reads it, and there is no masked phone call to fall back to yet | Telephony vendor problems or cost, once a number provider is contracted |
| `min_supported_app_version` | remote config | Nothing yet: meant to block versions below it, but no build compares it with its own version, 1.6.1 included | Broken or insecure app release, once a build that compares it is in users' hands. Until then RB-15 |
| `ops.outbox_max_age_seconds` | remote config (server only) | Health outbox check skipped when absent | Health tuning |
| `kyc.id_details` | flag, off since `20261230210000` | The ID form asks for no first name, surname or birth date, **and the server keeps none of them** when they are sent all the same. While it is on, `submit_identity` takes a form only with all three, app 1.7 and later and the website ask for them, and an officer reads them beside the number and the photo. Older apps send none and go on as before, and Ask Suskii's facts are worded for both, on and off | On once the privacy policy names the legal name and the birth date, and once it is decided what somebody with a single legal name types |
| `kyc.verification_entry` | flag | Nothing: no build and no website reads it. Meant to show "temporarily unavailable" in place of the way into verification | Identity vendor outage (RB-05), once a build reads it |

Add a row here whenever a feature ships with a new switch. Features in Phases 3–7 (payments per method, payouts, SOS partner dispatch) each get one before launch.

## Symptoms

- A feature causing harm or cost: wrong prices shown, abusive AI output, payment method failing, SMS pumping, vendor outage.
- An app release crashing or insecure (crash-free sessions below 99.5%, a security finding).
- A country must stop taking new users (regulator, partner or legal instruction).

## Immediate actions

1. Open or join the incident (RB-01). Name the switch you are about to flip in the incident channel **before** flipping it.
2. Flip it. **Two people available:** the admin console (Configuration → propose; a second super admin signs, and the change applies on that signature; a feature flag needs one signature, a country going live two). **One person, and it cannot wait:** the break-glass SQL below in the Supabase SQL editor for the right project, with the IC's go-ahead and the second person's approval recorded in the incident log afterwards. Both paths write `audit.log`.
3. Verify with `get_bootstrap()` as below, then on a real device after a cold start.
4. Note the time; the app's next bootstrap is when users see it.

**Stop conditions:**
- Never flip a switch in the wrong project: check the project ref in the dashboard URL against the incident.
- Never delete a flag or config row to "turn it off": set `enabled = false` so the audit trail shows the change and it can be reversed.
- Never raise `min_supported_app_version` above a version that is actually available in both stores; users would be locked out with nothing to update to.
- Never use a client flag as the only protection for money or personal data (see the limit above).

## Resolution — exact commands

Turn a feature off globally:

```sql
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.voice', NULL, false, 100, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = EXCLUDED.enabled;
```

Every command here is an upsert. A plain `UPDATE` of a row that does not exist changes nothing and
still reports success, and staging had no switch rows at all until 2026-10-26.

Turn it off for one country (creates the override row if missing):

```sql
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.voice', 'NG', false, 100, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = EXCLUDED.enabled;
```

Roll out gradually (users are bucketed stably by user id; anonymous users only see fully rolled-out flags):

```sql
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('concierge.voice', NULL, true, 10, true)
ON CONFLICT (key, country_code) DO UPDATE SET enabled = EXCLUDED.enabled, rollout_pct = EXCLUDED.rollout_pct;
```

Force an app update:

```sql
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('min_supported_app_version', NULL, '{"android": "1.4.2", "ios": "1.4.2", "web": "1.4.2"}', true)
ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;
```

Stop new users in a country (existing users and in-flight jobs continue):

```sql
UPDATE public.countries SET status = 'disabled' WHERE code = 'KE';
```

Changing a country's status is a four-eyes action in the admin console (target `country`). The SQL above is the break-glass path: record the second person's approval in the incident log.

Verify:

```sql
SELECT public.get_bootstrap('NG', 'android') -> 'feature_flags';
SELECT public.get_bootstrap('NG', 'android') ->> 'min_supported_app_version';
SELECT action, target_id, before, after, created_at
FROM audit.log WHERE target_table IN ('public.feature_flags', 'public.remote_config', 'public.countries')
ORDER BY id DESC LIMIT 5;
```

Expected: the flag shows the new value, and an audit row records the change.

### Rehearsal record

| Date | Environment | What ran | Result |
|---|---|---|---|
| 2026-10-13 | Local CLI stack | The four commands above for `concierge.voice` (global and NG) and `min_supported_app_version`, then the three verify queries; values restored afterwards | `get_bootstrap('NG', 'android')` showed `concierge.voice: false` and `1.4.2`; `audit.log` had one `update` row per statement. The step-2 text above was out of date (it predated the admin console) and is corrected |
| 2026-10-26 | **Staging** (`suskii-staging`) | The upsert commands above: `concierge.voice` off globally and for NG, `min_supported_app_version` to 9.9.9, then `get_bootstrap('NG', 'android')` and `audit.log`; backed out to the launch defaults (0.1.0, NG override deleted) | Worked as written. **Finding:** before the rehearsal, staging had **no** `feature_flags` rows and no `min_supported_app_version`, so the old `UPDATE` commands would have changed nothing and reported success. Fixed: the commands are upserts, and `…20261026130000_launch_switches` creates the switches, off, in every environment |

## Backout

Run the same statement with the previous value (take it from the audit row's `before`). For a forced update, lowering the minimum version immediately unblocks users on their next bootstrap.

## Communication

- Support gets a one-line script whenever a user-visible feature is switched off.
- A forced update or a country switched off needs client approval and a user-facing message (RB-01 comms).
- Write it in `HANDOFF.md` when a new switch is added or a switch's meaning changes, for whoever works on the apps.

## After the incident

- Decide whether the switch stays off, and record why in the incident write-up.
- If a switch was missing when needed, adding it is a follow-up task.
