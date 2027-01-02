# RB-15 — Releasing the mobile app to Google Play and the App Store

| | |
|---|---|
| Owner | Claude Code (pipeline) / client (store accounts, signing, review answers) |
| Severity | SEV2 when a released build is broken in the field; otherwise a planned procedure |
| Last rehearsed | **Partly, 2026-10-13**: `mobile-release` run #1 built and signed the prod AAB (version code 10) with the upload key, upload off, and the owner reports it is live on Google Play. The Play upload, review and rollout steps have not been run by the pipeline; §3.4 is the procedure for taking over |
| Related | [ADR-0015](../adr/0015-environments-from-the-define-file.md), [ADR-0017](../adr/0017-store-identity-and-release-signing.md), [RB-13](RB-13-kill-switch-and-forced-update.md) (forced update), `.github/workflows/mobile-release.yaml`, `apps/mobile/fastlane/`, audit [2026-09-27](../audit/AUDIT-2026-09-27.md) Y.1 and Y.10, drafts in [`docs/store/`](../store/) |

The user asked for this file as `RB-store-release.md`; it is numbered RB-15 to keep the runbook
index in order.

**What is verified and what is not.** Everything in this runbook that runs on Linux has been run:
Fastlane parses and every option name matches 2.240.1, the workflows pass `actionlint` and
`shellcheck`, the define-file scripts are tested, the App Links files and the account-deletion
page are served and smoke-tested. The environment this was written in cannot reach Google's Maven
repository and has no macOS, so the Android and iOS builds were first compiled by CI:
`mobile-native.yaml` (prod release bundle, dev release APK, merged-manifest permission check) and
`mobile-ios.yaml` (iOS release, unsigned) **both passed on 2026-09-28** (PR #41). The first Android
run found a foreground-service declaration from `geolocator` (audit Y.35), now stripped. What is
still unverified is everything after compiling: signing, upload and review, which need the store
accounts.

## 1. Client actions — nothing ships until these are done

Numbers continue the client action list in [timeline.md §5](../plan/timeline.md). Items marked
**(9)** are that list's action 9, split into what it actually involves.

| # | Action | Needed for | Hand to Claude Code as |
|---|---|---|---|
| 9a | **Google Play Console developer account** for the operating entity (organisation account; D-U-N-S and identity verification) | Any Play upload | Invite to the Console with Release manager |
| 9b | **Apple Developer Program membership** for the entity (organisation; D-U-N-S) | TestFlight, App Store | The 10-character **Team ID** |
| 17 | **Confirm the app identifier `com.suskiierrands.app`** on both stores. It cannot be changed after the first upload (OD-26) | First upload | A yes, or the identifier to use instead |
| 18 | ~~**Choose the domain**~~ **Done 2026-10-24: `suskiierrand.com`**, registered by the owner through Cloudflare Registrar (auto-renew on, expires 2027-10-24), its DNS on Cloudflare's Free plan. Note the spelling: no final "s", unlike the app name and `com.suskiierrands.app`; `suskiierrands.com` was registered on 2026-06-02 at Host Africa (Pty.) Ltd., owner unconfirmed. App Links, the privacy and terms URLs, the support email and the store listings all use the placeholder `suskii-errands.example` today | App Links, listings, legal links | The domain; Claude Code replaces the placeholder in `apps/mobile/config/env/*.json` and `fastlane/metadata` |
| 19 | **Brand artwork**: a 1024 × 1024 icon master with no transparency, a 1024 × 500 Play feature graphic, confirmation of the brand colours. The owner's logo of 30 December 2026 (ADR-0069); `python apps/mobile/tool/brand/brand_icons.py` writes the app's files and `--store DIR` Play's icon and feature graphic | Listing, launcher icon | Files; Claude Code re-runs the generator from the master |
| 20 | **Play: create the app** in Play Console with package `com.suskiierrands.app`, accept **Play App Signing** (Google holds the app signing key), and create the **upload key** (§3.1) | First Android upload | The four `ANDROID_UPLOAD_*` secrets (§3.1) set in the GitHub environment, not sent to anyone |
| 21 | **Play: service account** with release permissions on the app, for the Play Developer API | Automated uploads | `PLAY_SERVICE_ACCOUNT_JSON` secret |
| 22 | **Apple: register the App ID** `com.suskiierrands.app` with **Push Notifications**, **Associated Domains** and **Sign in with Apple** enabled (the app's entitlements ask for all three; a profile without them fails signing), and create the app record in App Store Connect | First iOS upload | — |
| 23 | **App Store Connect API key** (Users and Access → Integrations). Automatic signing with `-allowProvisioningUpdates` creates certificates and profiles, which needs the **Admin** role — `VERIFY-IN-RESEARCH` whether App Manager suffices | Signing and TestFlight | `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the .p8 contents), `APPLE_TEAM_ID` |
| 24 | **Privacy policy and terms** at the listed URLs, approved by counsel (OD-24, action 16) | Both stores refuse a listing without a privacy policy | Published pages |
| 25 | **A review account**: an email address and a password on the **production** project, with the email confirmed and the account signed in once, so reviewers can sign in without creating one. **Not a phone number**: there is no sign-in by phone in any build since 1.5.0, and phone sign-in is off on every deployed project from 2026-12-20 (`write-remote-config.sh`), so a phone test OTP cannot sign anybody in | Apple guideline 2.1; Play "App access" | The email and password, entered in App Store Connect's review information and Play's App access — never committed. **Play: set on the sandbox 2026-10-25 as a phone number with a test OTP** (`suskii-prod`'s Auth → Phone), which no current build can use. **The account on production was made on 2026-12-23** by the owner: a customer in Nigeria with an email address and a password, confirmed, with no address of a real home in it. It takes the old login's place in Play's *Sign-in details*, because Play's reviewers cannot create accounts. While Suskii Meet is open to testers only, the account is one of them (RB-17 section 8, OD-94; done the same day): the store forms describe Meet, and the reviewer has to find it. **A login counts as saved only when *Publishing overview* lists it** under the changes not yet submitted: the page's own *Save* comes after the small window's button |
| 26 | **Store questionnaires**: Play Data safety and Apple App Privacy (drafts in `docs/store/`), Play content rating (IARC) and target audience, Apple age rating (the updated questions have been mandatory since 31 Jan 2026 [V]), Play's **precise-location declaration** (enforced from 27 Jan 2027 [V] REPORT §10) | Submission | Answers entered in the consoles |
| 27 | **Firebase project** (FCM) and an **APNs key** uploaded to it | Push notifications — not in the app yet (§6) | Firebase config values |
| 29 | **Google sign-in** (built 2026-10-24, ADR-0021): in Google Cloud, OAuth clients for **web**, **Android** (package `com.suskiierrands.app` with the Play app-signing SHA-1 and the upload-key SHA-1) and **iOS** (bundle id) | The Google button in a real build | The client IDs (public identifiers) into `config/env/<env>.json` as `GOOGLE_WEB_CLIENT_ID`, `GOOGLE_IOS_CLIENT_ID`, `GOOGLE_REVERSED_CLIENT_ID`, and into the deploy environment as `GOOGLE_CLIENT_IDS` (web first) with `GOOGLE_SKIP_NONCE_CHECK=true`; the web client secret as `SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET` for the website |
| 30 | **Sign in with Apple**: a **Services ID** and a **Sign in with Apple key** in the Apple developer account (the App ID capability is action 22) | The Apple button (iOS and website) | `APPLE_CLIENT_IDS` (bundle id, plus the Services ID for the website) and `SUPABASE_AUTH_EXTERNAL_APPLE_SECRET` in the deploy environment |
| 31 | **Google Maps** (built 2026-10-24, ADR-0022): a Google Cloud project with the **Maps SDK for Android**, **Maps SDK for iOS** and **Maps JavaScript API** enabled and **billing** on; one key per platform, restricted (Android: package + SHA-1s — for the Play build that is the **app signing** key's SHA-1 from Play Console → App integrity, because Play re-signs what users install, plus the upload key's; iOS: bundle id; web: the site's domains) | The pickup map in the app and on the website (without a key both show a "use my location" card instead) | `GOOGLE_MAPS_API_KEY` as a GitHub Actions secret (the app builds read it), `NEXT_PUBLIC_GOOGLE_MAPS_API_KEY` in the website's hosting environment. Never in the repository: the secret scanner fails on a Google key |
| 32 | **Test-APK signing key** (2026-10-24, owner's request): run `apps/mobile/tool/new_test_key.ps1` once on your own computer. It creates a PKCS12 key in `%USERPROFILE%\suskii-test-key` (keep that folder; it is not the Play upload key of action 20) and prints four values and the key's SHA-1 | The `dev-latest` test APK installs over the previous one instead of needing an uninstall, and the Maps key (action 31) can be restricted to the test app: package `com.suskiierrands.app.dev` plus that SHA-1 | Four GitHub Actions secrets: `ANDROID_DEV_KEYSTORE_BASE64`, `ANDROID_DEV_KEYSTORE_PASSWORD`, `ANDROID_DEV_KEY_ALIAS`, `ANDROID_DEV_KEY_PASSWORD`. `mobile-native` uses them for builds of `main` only; until they exist it signs with the runner's throwaway debug key |
| 28 | Optional: a **Sentry** project | Crash reports from release builds | `SENTRY_DSN` secret (a public client key) |
| 4, 7, 11 | Merchant accounts, identity vendor, LiveKit and telephony — already on the list | Payments, KYC, calls | As listed there |

**The store listing must not promise what the build cannot do.** Payments need action 4, in-app
calls need action 11, the concierge needs Phase 7's service. `fastlane/metadata` describes the
core loop only; re-read it against the build before every submission (Apple 2.3.1, Play's
misleading-claims policy).

Applied 2026-10-25, before the first Play submission. Build 20 cannot take payments (no
gateway, action 4), so the "money is held until the job is done" section, the "get paid…
earnings, payouts" line and the iOS promotional text's "pay only when the job is done" were
removed. **Put them back in the same change that makes payments work.** The ID-check claim stays:
`private.is_active_provider` requires `provider_verification = 'verified'`, and a verification
officer reviews the documents by hand, so the claim does not depend on the identity vendor.

## 2. What the build is

| | Android | iOS |
|---|---|---|
| Identifier | `com.suskiierrands.app`; `.dev` / `.staging` suffixes | same |
| Name | Launcher label `Suskii : E&M` (prod and dev, since 2026-12-08, ADR-0044; before that `Suskii Errands`, the test APK carrying the real name at the owner's request 2026-10-24), `Suskii Staging`. The store name is `Suskii : Errands & Meet` | same |
| Environment | `--dart-define-from-file=config/env/<env>.json` (ADR-0015); release builds use `build/env/<env>.json` with the backend values merged in by `tool/write_release_env.sh`, which refuses a staging or prod build without a backend, and a prod build carrying a RevenueCat Test Store key (`test_...`) | same, plus `tool/write_ios_defines.sh` for the bundle id, name and link host |
| Version | `pubspec.yaml` `version: 1.0.0+N` — the name is semver; the build number comes from the workflow: `BUILD_NUMBER_FLOOR + run_number × 10` (the floor is a repository variable, 0 when unset), or the `build_number` input to force one. It only ever goes up | same |
| SDK levels | min 24, target and compile **36** (Play requires 36 for new apps and updates since 31 Aug 2026 [V] developer.android.com/google/play/requirements/target-sdk) | min iOS 15.0; built with **Xcode 26** (required for uploads since 28 Apr 2026 [V] developer.apple.com/news/upcoming-requirements) |
| Shrinking | R8 + resource shrinking; `proguard-rules.pro`; mapping file kept with the build | Dart `--obfuscate` with `--split-debug-info`; symbols kept with the build |
| Devices | phones, portrait | iPhone only (`TARGETED_DEVICE_FAMILY = 1`), portrait |
| Plugins | Gradle | Swift Package Manager (Flutter 3.47's default). There is no Podfile because no plugin needs CocoaPods; if one ever does, `flutter build ios` generates it — set `platform :ios, '15.0'` in it and commit it |

### Permissions, and why each is there

| Permission / key | Platform | Why | When it is asked |
|---|---|---|---|
| `INTERNET` | Android | Everything. Its absence from the main manifest was audit Y.1 (Critical) | Not a runtime permission |
| `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` / `NSLocationWhenInUseUsageDescription` | both | A customer's pickup point ("use my location" on the request form, ADR-0022). An online provider's position every 45 s while the app is open, because matching only considers a fix younger than two minutes (audit AA.1). While a provider is on a job: the customer's live map (broadcast on the job's channel, ADR-0009), the trip trail through the heartbeat, and the 150 m pickup geofence when they mark arrival (`set_job_status`, transition 13). Suskii Meet sorts meet-ups by distance (asked per visit, not stored). Fine, because coarse cannot resolve 150 m. Foreground only; there is no background location (OD-27) | When the person taps "use my location", goes online, starts a journey (after an in-app explanation they can decline and still travel) or opens Suskii Meet; never at launch |
| `NSCameraUsageDescription` | iOS | Photographing an ID document, a receipt or proof of a finished job | When the person chooses "Take a photo" |
| `NSPhotoLibraryUsageDescription` | iOS | Choosing such a photo from the library | When the person chooses "Choose from library" |
| — (no CAMERA, no READ_MEDIA_*) | Android | `image_picker` hands off to the system camera and the Android photo picker, which need no permission | — |
| `POST_NOTIFICATIONS` | Android | Push notifications (FCM, build 21) | Once, after the first sign-in |
| `VIBRATE` | Android | The job alert's vibration (ADR-0059). Merged from `flutter_local_notifications`, which also shows a job alert while the app is open; the `job_alerts` channel it creates carries the sound and the pattern | Not a runtime permission |
| `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`, `BLUETOOTH_CONNECT` / `NSMicrophoneUsageDescription` | both | In-app calls between the two people on a job (LiveKit, 2026-10-26). Audio only, never recorded; `CAMERA` is stripped from the merged manifest because a voice call never uses it. Data safety declares audio as collected and processed ephemerally. The microphone and Bluetooth are declared `required="false"` as hardware features, or Play drops devices without them (build 21 lost 30) | When the person starts or answers a call |

The country a new account is created in is read without any permission: the mobile network the phone is registered on and the SIM's country (Android `TelephonyManager`), or the time zone and region (iOS), then the locale (`lib/app/device_country.dart`, 2026-10-24). It is sent once, as sign-up metadata. The store drafts in `docs/store/` declare it as approximate location; `VERIFY-IN-RESEARCH` whether a country-level inference needs that declaration.

Not declared, on purpose: background location, contacts, phone state, foreground services. (The
microphone and notifications were on this list until calls and push were built, 2026-10-26.) `mobile-native.yaml`
fails if a plugin adds a sensitive permission or a foreground service type to the merged manifest.
The first compiled build caught one: `geolocator` adds `FOREGROUND_SERVICE_LOCATION` and a
`location`-typed service for tracking with the app closed. The app never starts that service, so the
manifest strips the permission and the type (`tools:node="remove"`, `tools:remove`), which keeps a
foreground-service declaration off the Play listing; the service itself stays because the plugin binds
it to deliver the in-app position stream. OD-27 is where that changes.

### Other store-facing settings

- **Network**: HTTPS only and system CAs only in staging and prod (`res/xml/network_security_config.xml`); dev adds cleartext to the emulator's host loopback for `supabase start`.
- **Backups**: off (`allowBackup=false`, `data_extraction_rules.xml`). The session is in Keystore-backed storage no other device can decrypt; a restored copy would strand the user.
- **Screens with money, identity documents and PINs** block screenshots on Android (`FLAG_SECURE`) and are blurred in the iOS app switcher.
- **Encryption**: `ITSAppUsesNonExemptEncryption = false` — the app uses only the operating system's HTTPS. Revisit if anything adds its own cryptography.
- **Privacy manifest**: `ios/Runner/PrivacyInfo.xcprivacy`. It must match the App Privacy answers.
- **App Links / Universal Links**: `https://<host>/app/<route>` opens `<route>`. The marketing site serves `/.well-known/assetlinks.json` from `ANDROID_CERT_SHA256` (the SHA-256 of Play's app signing key and of the upload key, comma-separated, from Play Console → App integrity) and `/.well-known/apple-app-site-association` from `APPLE_TEAM_ID`. Both are inert until those variables are set.
- **Account deletion**: in the app (Profile → Settings → Delete account), on the web (web-customer settings), and described at `https://<host>/<locale>/delete-account` — the URL Play's Data safety form asks for.

## 3. One-time setup

### 3.1 The Android upload key (client present; the key never leaves their control)

```bash
keytool -genkeypair -v -keystore upload.jks -alias upload -keyalg RSA -keysize 4096 \
  -validity 10000 -storetype PKCS12
base64 -w0 upload.jks   # the value of ANDROID_UPLOAD_KEYSTORE_BASE64
```

Set `ANDROID_UPLOAD_KEYSTORE_BASE64`, `ANDROID_UPLOAD_KEYSTORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS`
(`upload`) and `ANDROID_UPLOAD_KEY_PASSWORD` as secrets of the GitHub **prod** environment (and
staging, if staging goes to Play). Keep the `.jks` and its passwords in the client's password
manager: with Play App Signing a lost upload key can be reset through Play support, but not quickly.

**Never commit a keystore, a `key.properties`, a `.p8`, a `.p12` or a provisioning profile.** The
`.gitignore` files refuse all of them; gitleaks in `security.yaml` is the second line.

### 3.2 GitHub environments

`dev`, `staging` and `prod` environments (RB-14 creates them for the backend) each carry
`SUPABASE_URL`, `SUPABASE_ANON_KEY`, optionally `SENTRY_DSN`, and the signing and store secrets
above. Give `prod` required reviewers, so a production upload needs a second person.

Set the two backend values with `python supabase/tools/set_app_backend.py <project-ref> prod`
(or `staging`, `dev`, and `web-production` for the websites) rather than by copy and paste. It reads
the project's publishable key, proves it against that project's Auth API, and never prints it. It
refuses a project that the matching deploy environment does not deploy to (`production` for `prod`
and `web-production`), because an app built with another project's key signs nobody in. A build
made earlier keeps the backend it was built with.

### 3.3 First upload to Play

Play expects the first bundle of a new app through the Console. `VERIFY-IN-RESEARCH` whether the
Developer API accepts a first upload today. If not: run `mobile-release` with `upload: false`,
download the `android-prod-*` artifact and upload `app-release.aab` to the internal track by hand.
Every later release goes through the workflow. For this app that is settled [V]: the first bundle
(versionCode 10) went through the Console, and the API accepted the next one (versionCode 20,
2026-10-25, `mobile-release` run #3). The question stays open only for a brand-new app.

### 3.4 The app is already on Play (owner, 2026-10-24)

The owner reports the app is live on Google Play. **What the run history shows [V]**:

- `mobile-release` run #1 (2026-10-13, `main` at `3fbf3ca`, started by the owner) built the
  **prod** App Bundle: package `com.suskiierrands.app`, version code **10**.
- It was signed with the upload key held in the `prod` environment's secrets, with upload off.
  The artifact `android-prod-10` (kept 90 days) was then uploaded to Play by hand, as §3.3
  expects for a first upload.
- Its define-file step passed for `prod`, so the `prod` environment has a `SUPABASE_URL`.
- **No `deploy-production` or `infra-deploy` run exists**, and every `pipeline-main` deploy to dev
  and staging was skipped. Unless migrations were pushed to that project by hand, the build on
  Play calls a database with no schema and cannot load.

Before the workflow uploads anything, confirm four facts in Play Console, and stop if any one does
not match:

1. **Package.** Play Console → the app → Dashboard. It must be `com.suskiierrands.app` (OD-26);
   the prod build has no suffix. If it is anything else, stop and ask the owner: a package name
   cannot change, and building another one means a second listing.
2. **Highest version code.** Test and release → App bundle explorer, across every track. Run #1
   produced 10, and the next run number gives 20, so nothing is needed if 10 is the highest.
   If anything higher was uploaded by hand, set the repository variable `BUILD_NUMBER_FLOOR` to
   that number. The next run then uploads `floor + run × 10`, and Play does not refuse it as a
   duplicate or a downgrade.
3. **The upload key.** Test and release → App integrity → upload key certificate. Its SHA-1 must
   match the keystore behind `ANDROID_UPLOAD_KEYSTORE_BASE64`
   (`keytool -list -v -keystore upload.jks`). If the keystore that made the first upload cannot
   be found, request an upload key reset in the same page and register a new key per §3.1.
4. **What it talks to.** A build made with `config/env/dev.json` runs on demo data. If the build on
   Play was one, every installed copy is a demo until an update ships with a production backend.
   `tool/write_release_env.sh prod` refuses to build without one, so the backend comes first
   (RB-14, then RB-08 for the country).

**Answers, read in Play Console on 2026-10-24 [V]** (public certificate fingerprints only):

| Fact | Answer |
|---|---|
| Package | `com.suskiierrands.app`, the Play app "Suskii Errands" on the personal developer account Hubert.dev (closed test of 12 testers × 14 days needed before production). Renamed "Suskii : Errands & Meet" on 2026-12-08 (ADR-0044) |
| Tracks | **Internal testing only**; nothing on production, so "live on Play" means the internal track |
| Highest version code | **20** (1.1.0), uploaded by `mobile-release` run #3 on 2026-10-25, **the first automated upload**. Its release notes are `changelogs/20.txt`, and it is "Available to internal testers". Before it there was 10 (1.0.0), uploaded by hand. `BUILD_NUMBER_FLOOR` is still not needed: run #2 failed before Play's edit was committed, so 20 was still free. Until the app has been reviewed, testers see the temporary name "com.suskiierrands.app (unreviewed)" |
| Play App Signing | On. App signing key SHA-256 `43:10:2F:32:2B:BF:FB:B5:6C:86:1B:9C:F6:B6:DB:0A:E7:7A:B0:CD:2E:0A:F2:05:28:AC:F9:58:53:5E:DD:98`, SHA-1 `57:FF:13:32:15:D6:B5:82:90:2D:5E:F4:44:DA:90:92:8B:E2:ED:37` (read from `deployment_cert.der`, Download certificates on the App signing page, whose SHA-256 matches). These two and the upload key's SHA-1 are what the Maps Android key and the Google sign-in Android client must list |
| Upload key | Created 2026-10-13 on the owner's PC (`C:\Users\HP\suskii-signing\upload.jks`, not in git); `CN=Suskii Errands, O=Suskii Errands, C=NG`, SHA-1 `1A:8F:D5:25:30:C3:5A:6B:6B:68:41:FD:A7:85:B8:D4:C5:D0:87:D7`, SHA-256 `1E:F8:10:8D:52:5C:A1:F7:4C:DB:6D:92:32:02:D6:35:3B:08:B4:7A:80:F3:98:E6:2F:0E:FE:A6:75:43:83:85` (read from the signed bundle of run #1). The four `ANDROID_UPLOAD_*` secrets in `prod` hold this key |
| App content (Play) | Read and set on 2026-10-25. **Saved**: Ads (none); Government app (no); Health features (none); Advertising ID (no — build 20's merged manifest has no `AD_ID`); Target audience (18 and over only, OD-28); Sign-in details (the review account above); Content ratings (IARC, "All other app types"). Every rating is 18+ or close to it (ESRB Mature 17+, PEGI 18, IARC 18+, South Korea 19+, USK 18+; Brazil all ages). Almost all of that comes from one answer: **cash rewards = yes**, because referrers are paid cash. That answer also brings a "Cash rewards" descriptor and, in Germany, "Gambling with cash payouts". The owner kept it, because it is literally true and matches adults-only. Revisit it with counsel (OD-12) if referral payouts change. **2026-12-01: no longer true.** Direct payment (ADR-0025) has no referral reward, so the retake that adds Meet answers it **No**; the answers, and Child Safety Standards, Restrict Minor Access and the Meet Data safety rows, are in `docs/store/play-console-meet-declarations.md`. Record the new certificate here when the retake is saved. **2026-12-15: no longer true either.** Direct payment is removed (ADR-0051): the next errands release pays only in the app, and in-app mode carries the referral rewards again (OD-01 … OD-03; `referral_earnings` counts toward what the referrer may withdraw, `private.available_minor`). So the IARC questionnaire must be **retaken with the in-app build**, and the cash-rewards question answered **Yes if referral commissions pay out in cash**. That is the 2026-10-25 answer, with its *Cash rewards* descriptor. Do not carry the direct-era No forward. Record the certificate here Privacy policy (`https://suskiierrand.com/en/legal/privacy`, PR #79) and Data safety (`docs/store/play-data-safety.md` records what was saved and where it differs from the draft) saved later the same day, so 9 of 10 were saved. **Financial features** was saved last, so **all 10 are saved** and App content shows nothing needing attention. It declares *Mobile payments and digital wallets* (providers' earnings balance and withdrawals; customer payments held until completion) and *Rewards, points … and other incentives* (cash referral rewards, promo codes); Play asked for no documents. This is the owner's provisional answer: counsel confirms it with OD-12, and the declaration can be edited. **Open**: the precise-location declaration has not appeared yet. Saved declarations wait in Publishing overview until they are sent for review. **2026-12-15 (ADR-0051): the Financial features declaration must change before the in-app build ships.** It says *My app doesn't provide any financial features* (2026-10-26, `docs/store/play-data-safety.md`), which was true only while payment was direct. The in-app build takes customers' payments, holds them until completion and pays providers out, so declare it again from the Faberon organisation account (the transfer meets OD-29's account half), with counsel's wording (OD-12). Send it for review with that build, not after. The cut-over itself is RB-08 *Cut-over from direct to in-app*. **2026-12-21 (build 38): done, with the owner's approval, and waiting in Publishing overview** (managed publishing has been on since that afternoon). Financial features declares *Mobile payments and digital wallets* only, and Play asked for no documents. The IARC questionnaire was retaken (cash rewards No while no cash reward is paid, so retake it before a referral rate above 0; digital purchases Yes), giving 3+ / Everyone / PEGI 3 / USK all ages with *Users Interact*, *Shares Location* and *In-App Purchases*, and Brazil 14+; record the certificate number here once Google accepts it. Data safety is as `docs/store/play-data-safety.md` *Saved in Play Console on 2026-12-21*. **Sign-in details still describe the old phone login**, which no current build can use: the owner replaces them with an email review account on production before anything is sent |
| Store listing (Play) | Set on 2026-10-25. **Store settings**: App → Lifestyle (the iOS primary category). Contact `support@suskiierrand.com` (Cloudflare Email Routing forwards it to the owner, see `infra/web/README.md`) and `https://suskiierrand.com`. Play publishes contact details at once; the app had no public listing then. **Default listing**: name, short and full description from `fastlane/metadata/android/en-US`, saved as a draft. The 512 px icon (the launcher icon's layout: the logo on `#E01405`) and the 1024 × 500 feature graphic (logo, brand gradient, Sora and Manrope) were generated from `packages/suskii_design/assets/brand/suskii_logo.png` and approved by the owner; both show the old logo until the release that carries the new one (ADR-0069). **Phone screenshots** come from `integration_test/store_screenshots_test.dart` on the `Medium_Phone` emulator (API 36.1), on mock data. Play's dashboard locks **Send for review** until the listing is complete. **Renamed 2026-12-08** (ADR-0044): the app name and the first two words of the full description, sent for review the same day with the AI asset declaration "Don't label assets" (owner: no listing image was made with AI) |
| Closed test (Play) | **Submitted for review 2026-10-25**, 14 changes in one submission: the store listing, store settings, the App content declarations and the first closed release. Track *Closed testing - Alpha*: Nigeria only; testers = the email list *Suskii internal* (24, the same people as internal testing); feedback to `support@suskiierrand.com`; release *20 (1.1.0)*, full rollout, notes from `changelogs/20.txt`. **Internal testing does not count toward production access.** Until this submission the app had only ever been on the internal track, so the 12-testers-for-14-days clock had not started. It starts once the release is approved and testers **opt in through the closed track's own link** (Testers tab, shown after approval). That link is not the internal one, so every tester opts in again. Play warned that the bundle has native code without debug symbols. It does not block review, but crash reports from native code will be unreadable until the build uploads them (`ndk.debugSymbolLevel` in `android/app/build.gradle.kts`) |
| Play rejection (2026-10-25) | The first submission was **rejected under Play Console Requirements**: "some types of apps can only be distributed by organizations", area *Developer Account*. The trigger was the Financial features declaration (*Mobile payments and digital wallets*): Google reserves "financial products and services" for organisation accounts, and Hubert.dev is personal. Fixed 2026-10-26 by declaring *My app doesn't provide any financial features*, which is true of build 20 (no gateway, no money moves), and the same 14 changes were resubmitted. **Gate: before a Play build takes payments, settle OD-29** (register the business, get a D-U-N-S number, move to an organisation account). Then declare the real features again; `docs/store/play-data-safety.md` has the history |
| Maps key (Android) | `Suskii Errands Android maps` in `suskii-prod`, created 2026-10-25. It is restricted to `com.suskiierrands.app` with the two SHA-1s above, and to the Maps SDK for Android, the only API it can call. It is `GOOGLE_MAPS_API_KEY` in `prod`, set without passing through the clipboard |
| Play Developer API | Service account `play-publisher@suskii-prod.iam.gserviceaccount.com`, release and store-presence permissions on this app only; its key is `PLAY_SERVICE_ACCOUNT_JSON` in `prod` |
| Backend behind the build | `prod` project ref `slfbtdwzoijgzqszfufp` (Supabase Free, London). **Not empty**: on 2026-10-13 the owner chose to use it as a test sandbox, so the 70 migrations up to `20261013120200` were pushed by hand (`supabase db push`, outside RB-14), **the dev seed was loaded**, and Auth was set in the dashboard (the two Postgres hooks, email OTP of 6 digits through the owner's Gmail SMTP, templates showing the code). The eight migrations from `20261013120300` were pushed the same way on 2026-10-25, with the owner's approval, so the sandbox matches `main` (78 migrations). Nigeria is still `live` and the testers' accounts are intact. Internal testers have signed in to it. It must be wiped or recreated before production is deployed through RB-14, because production is built from migrations only. **Decided 2026-10-25 (owner, on Claude Code's recommendation): keep it as the testers' sandbox until launch, then recreate it as a new project.** Wiping it now would only break the internal build: production starts with every country disabled, and none can go live before a payment gateway exists (RB-08). A new project at launch carries no sandbox history and lets RB-16 take its preferred path, with the KEK created before the first push. The new ref means new `SUPABASE_URL` and `SUPABASE_ANON_KEY` values in `prod` and a new build, which launch needs anyway. **Until then, do not run `deploy-production` against it.** Its config push sets Auth from `config.toml`, which has neither the SMTP server nor the code-showing templates that testers' sign-in depends on, and the push may reset them. That is not verified either way; do not find out on this project |

The whole sequence, from those checks to an AAB on the internal track, is written as a prompt for
an agent with the owner's credentials: [`docs/prompts/PLAY-UPDATE-AND-GO-LIVE.md`](../prompts/PLAY-UPDATE-AND-GO-LIVE.md).

### 3.5 Sign in with Google (set up 2026-10-26, testers' sandbox)

Native sign-in: the app gets an ID token from Google through Android's Credential Manager and hands it
to Supabase (`signInWithIdToken`), so **no client secret is involved anywhere**. Four pieces have to agree:

| Where | What | State |
|---|---|---|
| Google Auth Platform, `suskii-prod` | App "Suskii Errands", External, **In production** since 2026-10-26; branding: home page, privacy policy and terms on `suskiierrand.com`, which is the one authorised domain; no logo | Any Google account can sign in. Name, email and profile are non-sensitive, so no verification and no user cap. A logo would require verification, so there is none. The consent screen still says "Suskii Errands" after the rename (ADR-0044): changing a production app's branding is the owner's call, because it can bring brand verification |
| OAuth clients, `suskii-prod` | Web `…-k9kdn28vvr1lmgn9qjcb9geof4ijn6u3` (the token's audience, the app's `serverClientId`); Android `…-am85g2rrghuhftvb0ffjps9app5j5d17` (cert `57:FF:…`) and `…-d3mgtbvmsakmk9pb64cf1jel5eumkjv5` (cert `1A:8F:…`), both `com.suskiierrands.app` | One Android client per signing certificate: Play's app-signing key and the upload key |
| Supabase Auth, sandbox `slfbtdwzoijgzqszfufp` | Google provider on; Client IDs: the web ID first, then both Android IDs; no secret; nonce check on | Set by hand: the pipeline never deploys the sandbox |
| GitHub `prod` environment | Variable `GOOGLE_WEB_CLIENT_ID` = the web ID; `mobile-release` passes it into the define file | From build 22 (internal track, then closed track: approved and live 2026-10-26 17:13). A build without it shows *This feature is not available yet* on the Google button, which is what build 21 did |

Verified on a phone with build 22, 2026-10-26: sign-in completed and the sandbox recorded the Google
identity. Staging has none of this yet: it needs its own clients and `GOOGLE_CLIENT_IDS` on the `staging`
environment, which `_deploy-supabase.yaml` pushes into Auth.

## 4. Releasing

1. **Version.** Bump `version:` in `apps/mobile/pubspec.yaml` (semver name; leave `+1`, the
   workflow sets the build number). Add `fastlane/metadata/android/en-US/changelogs/<versionCode>.txt`
   if the Play release notes should change, and `metadata/ios/en-US/release_notes.txt`.
   **Then force that number**: run `mobile-release` with the `build_number` input set to the
   `<versionCode>` the notes are named for. Left empty, the workflow picks
   `BUILD_NUMBER_FLOOR + run_number × 10`, which is almost never the file's number, and the upload
   step refuses a build with no notes rather than ship one silently without them. **1.6.0 is 36**:
   the first number above 35, the build live in production since 2026-12-04. **Superseded
   2026-12-21**: 36 and 37 went to internal testing only, and the launch build was to be 38, the first
   with OD-79's phone number at sign-up (`changelogs/38.txt`). **Superseded again 2026-12-22**: the
   launch build is **39** (`changelogs/39.txt`). The production release saved in Play Console on
   21 December holds 38, so put 39 in its place before anything is sent for review. Promote 39, never
   36, 37 or 38. **That came too late**: the upload of 39 on 23 December sent the saved release with 38
   along (step 4), and Google approved it nine minutes later. It stood under *Changes ready to
   publish* until the evening. **At 17:13 UTC 39 took its place**, sent with the new store text and the
   reviewers' login, and Google approved it by 17:29. The page now names *39 (1.6.0)* alone: read that
   once more before *Publish*, which waits for release day (RB-08, line g). Published on 24 December.
   **1.6.1 is 40** (`changelogs/40.txt`, prepared 2026-12-25). Its notes repeat that Suskii has moved, because
   somebody who still has 1.5.0 reads only the newest ones. **An upload also sends whatever is saved and unsent in
   Play Console:** look at *Publishing overview* before starting `mobile-release`.
2. **Green main.** `frontend-ci`, `mobile-native`, `mobile-ios` and `backend-db` green on the commit.
3. **Staging first.** Actions → `mobile-release` → environment `staging`, platforms `both`,
   track `internal`. Install from the internal track and TestFlight; run the smoke list in §5.
4. **Production.** Tag the commit `mobile-v<version>` (the workflow checks the tag equals
   pubspec's version) or run the workflow with `prod`. Android lands on the chosen track —
   `production` uploads as a **draft**, so a person starts the rollout in Play Console. iOS lands
   in TestFlight; submit for review from App Store Connect.
   **An upload to Play sends more than the build.** With it goes, for review, everything that is saved
   in Play Console and not sent yet: a release, the store text, the declarations, whatever the track of
   the upload [V, 2026-12-23: submission 15, source *API*, at the minute build 39 reached internal
   testing]. Google's default for that call is to cancel a review that is running and submit all
   changes ([`changesInReviewBehavior`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits/commit)),
   and `changesNotSentForReview` is there for the time after a rejection. So open *Publishing overview*
   before every upload: under *Changes not yet submitted for review* stands only what may go. Managed
   publishing keeps what Google approves behind *Publish*, so it stays on.
5. **Roll out gradually.** Play: staged rollout 5% → 20% → 50% → 100%, a day apart, watching
   crash-free sessions and support tickets. App Store: phased release for automatic updates.
   **1.6.0 is the exception and goes to everybody at once (100%)**: 1.5.0 stops working the same day,
   so every phone has to be offered the update (RB-08, *Phase B*).

**The direct-to-in-app release (ADR-0051).** The first errands build after `20261215130000` is not an ordinary release. It must ship on release day, against a backend that has that migration (the new production project), with the declarations above changed and the IARC questionnaire retaken. Follow RB-08 *Cut-over from direct to in-app* rather than this section alone. Its golden screenshots (payment, request detail, create request, profile, provider offers) are re-recorded on Linux CI before the release, never on Windows.

**Stop conditions.** Never upload a build whose define file had no backend (the script refuses;
do not work around it). Never commit or paste signing material to get a build through. Never
submit a listing that describes a feature the build does not have.

## 5. Smoke list on a real device, per release

The app opens on the sign-in page, with nothing before it · sign in with the review account
(row 25) · create and publish a request · receive and accept an offer ·
reach checkout (and, once a gateway exists, pay into held funds) · chat · as a provider, start a
job and mark arrived (location prompt appears at that tap, and a refusal still allows a manual
arrival) · open a KYC step and photograph a document · Settings → export data · Settings → delete
account → sign in again → keep the account · an `https://<host>/app/customer/wallet` link opens
the wallet · the app-switcher shows the blur on iOS; a screenshot of the wallet is blocked on
Android.

**Before a store build exists**, the demo app installs from a fixed link that `mobile-native`
republishes after every build of `main`:
`https://github.com/Hubert24hrs/Suskii_Errands_Mobile/releases/download/dev-latest/suskii-dev.apk`.
It is the `dev-latest` pre-release, published at the owner's request (2026-09-30). Because the
repository is public, anyone with the link can install it. That is acceptable only because the
dev build carries no backend address and no key. It runs on demo data, and any 6-digit code
signs in. Android asks to allow the install, because it is not from a store. It is signed with
the fixed test key of action 32 once those secrets exist; before that, with the throwaway debug key
of whichever runner built it, which changes every build, so Android refuses to install a new one
over the old one ("app not installed") until the old one is uninstalled. With the test key, each
new APK installs over the last; the one switch from the debug key to the test key needs a last
uninstall. If `dev.json` ever gains a backend, decide again whether this link should stay public.

## 6. Not built yet, and what each needs

| Item | Needs | Then |
|---|---|---|
| Push notifications (FCM, APNs) | Actions 27 and 22 | Add `firebase_messaging`, register the token with `register_device` (the RPC exists; the app does not call it yet), declare `POST_NOTIFICATIONS` and ask for it in context, add `remote-notification` background mode |
| In-app calls | **Built** 2026-10-26 (LiveKit) | Microphone declared above; update Data safety before the build reaches a track. The voice concierge is still to come |
| Sign in with Google and Apple | Google **working** for every tester from build 22 (§3.5, 2026-10-26); Apple needs action 30 | Apple appears on iOS only |
| Store screenshots (retake: the brand changed 2026-10-24, ADR-0019) | Action 19, a simulator and an emulator | `fastlane/screenshots/README.md` |
| Crash symbol upload | Action 28 and a Sentry auth token | Upload `build/symbols/*` and `mapping.txt` from the release artifacts |

## 7. A release is broken in the field

1. **Stop the rollout.** Play Console → the release → *Halt rollout*. App Store Connect → *Pause
   phased release* (or remove the version from sale if it is harmful).
2. **Contain.** If the fault is server-reachable, switch the feature off with its flag (RB-13).
3. **Fix forward.** Stores cannot downgrade an installed app: build a new version with a higher
   build number through §4. If users must not stay on the bad build, raise
   `min_supported_app_version` (RB-13) once the fix is live.
4. **Tell people.** SEV2 per RB-01; a status note in the app via remote config if many are affected.

## 8. After a release

- Record the version, build number, tracks and dates in `HANDOFF.md`.
- Keep the release artifacts (bundle, mapping, symbols, ipa, dSYMs) for the life of the version:
  without them a crash report cannot be read.
- Update this runbook where it was wrong, and set *Last rehearsed*.
