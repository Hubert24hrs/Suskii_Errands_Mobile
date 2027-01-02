# Google Play — Data safety (draft)

Answers derived from the code on 2026-09-28. Status: **draft, for the client and counsel**.

**Saved in Play Console on 2026-10-25** (App content → Data safety, not yet sent for review). What
was saved differs from this draft in four places; the form is the record, and this file keeps the
reasoning:

- **Contacts: collected.** A trusted contact is a name and a phone number the user types in
  (`trusted_contacts`, up to five). That is data about another person, so it is declared, as optional,
  for app functionality. The app never reads the phone's contact list, which is what the privacy
  policy now says.
- **Files and docs: collected**, optional, for fraud prevention: identity and police-clearance
  documents uploaded to `kyc-docs`.
- **Device or other IDs: collected**, for fraud prevention: the device-integrity verdicts and the
  per-handset signals the risk sweep uses.
  **From build 21 (push, 2026-10-26)** it is also for *App functionality*: the FCM push token,
  stored against the device row so notifications reach the phone. Google's Firebase delivers them
  as a service provider, so this is still not *shared*. The privacy policy lists it.
- **Name and email are optional** (a customer may leave the name blank, and at the time could sign
  in by phone instead of email; sign-in by phone has since been removed, see *From app 1.6.0* below).
  Name, email and user IDs are for app functionality and account management. Phone number is for
  fraud prevention and account management.

**From the build with Ask Suskii and in-app calls (go-live items 5 and 6, 2026-10-26), change the form
before that build goes to any track:**

- **Audio → Voice or sound recordings: collected, processed ephemerally**, optional, for app
  functionality. A call's audio leaves the phone for LiveKit while the call happens and is never
  stored or recorded (`calls` has no recording column, asserted by `25_calls_test`). The form's
  "Is this data processed ephemerally?" is **yes** for this type and no other.
- **Messages → Other in-app messages** gains Ask Suskii: what a person types to the assistant,
  stored redacted for 90 days, for app functionality.
- Still **not shared**: LiveKit and Google's Vertex AI process on Suskii's behalf (service
  providers), and the privacy policy names both.

**From app 1.5.0 (Suskii Meet v5, M1; 2026-12-01), change the form before that build goes to any
track.** The exact console answers, with the Child Safety Standards, content rating and target
audience changes that go with them, are in
[play-console-meet-declarations.md](play-console-meet-declarations.md) §4. In short:

- **Personal info → Other info** gains the date of birth, answered **Optional** because Meet
  itself is optional (it is required only to enter Meet; the age is
  computed on the server and no date is kept for anyone under 18) and the optional gender.
- **Personal info → Sexual orientation: collected, optional**, app functionality only: the optional
  "show me" preference, declared conservatively because it can imply orientation (OD-38). Read only
  by the person's own functions; never in staff tools, analytics or anyone else's export.
- **Photos** gain Meet profile and status photos and the optional verification selfie (deleted 30
  days after the decision). Each one is checked before anyone else sees it: file type, size and
  dimensions, metadata stripped, exact copies flagged and, from 1.6.0, Google Cloud Vision for nudity
  and violence. A person looks at one the check stops or could not look at (ADR-0065, 2026-12-22,
  which replaces the approval at upload of 2026-12-01). That changes no Data safety answer, and the
  privacy policy says it.
- **Messages** gain Meet chat; **App activity → App interactions** (likes, winks, matches,
  reactions, game answers) is newly collected; **Other user-generated content** gains bio, prompts
  and statuses.
- **Approximate location** gains the Meet area: one position is sent, reduced on the server to a
  geohash cell about 5 km across and the nearest city, and the exact point is not stored. Others see
  only a distance band and an area name.
- **Deletion**: partial deletion becomes **yes** (delete just the Meet profile, in the app); the
  delete-account page names Meet.
- Still **nothing shared**: what another member sees is what the person chose to show.

**From app 1.6.0 (the move to the new backend; phone sign-in removed everywhere 2026-12-20), change
the form before that build goes to any track.** The app and the website have offered only email and
a password, or Google, since 1.5.0, and every deployed backend has, from each project's next full
deploy, sign-up and sign-in by phone number switched off (`supabase/deploy/write-remote-config.sh`).
Entered in Play Console on 2026-12-21 (*Saved in Play Console on 2026-12-21*, below):

- **Email address** becomes **Required**: every account has one, typed at sign-up or taken from the
  Google account. Still for account management.
- **Phone number** becomes **collected, Required** from build 38 (OD-79, owner 2026-12-21), but never
  to sign in. Every account types a mobile number at sign-up, or at its first launch of build 38 or
  the website if it has none; it is stored encrypted (`private.contact_phones`) and only safety and
  support staff see it, for example to call somebody back after an SOS alert. Build 37 does not ask
  for it, so the form changes with the build that does. Other contact detail a person
  chooses to type: a business's contact phone (`organizations.contact_phone`), an on-site contact on
  a business request (`request_business_details`), a provider's mobile money payout number
  (`payout_accounts`, encrypted), and a phone Suskii staff may add when they open an account
  (`admin-onboard`). Trusted contacts, a provider's guarantor and, until build 39, a business member
  invited by phone are other people's numbers. The purposes were settled when the owner approved the form on
  2026-12-21: app functionality is added, and both 2026-10-25 purposes are kept.

**Also from build 38 (found by the 2026-12-21 release review; entered the same day, below).**
Meet Explore (`20261206170000`, 2026-12-06) and Meet's paid plans (ADR-0045) shipped after the
form was last saved, and neither is declared:

- **Personal info → Race and ethnicity: collected, optional**, app functionality: Meet's
  ethnicity field (`meet_profiles.ethnicity`), stored only with the `meet_sensitive_data` consent
  and shown on the member's Meet profile. Play lists it as its own type.
- **Personal info → Other info** gains Meet's optional basics: height, children, smoking,
  drinking, work, education, star sign, languages and mood.
- **Financial info → Purchase history** gains Meet plans and boosts, bought through Google Play
  and recorded by RevenueCat against a random reference (`meet_billing_customers.customer_ref`,
  never an email or phone). RevenueCat is a service provider, so this is still not shared.
  RevenueCat's own guidance [V] (its *Google Play's Data safety* page, read 2026-12-21) has
  purchase history collected, required and not ephemeral, for app functionality **and
  analytics**, so Analytics is added. The other types it lists do not apply: the app sets no
  customer attributes, has no advertising-ID integration and draws its own paywall (no
  RevenueCat Paywalls package), and approximate location is declared anyway.
- **Location → Precise location**: Meet's distance is measured between cells about 1 km across
  (geohash 6, `distance_point`), smaller than Play's 3 km² line for approximate location, so it
  belongs under precise location, which is already declared. Add it to that row's description.
- **App activity → App interactions** gains Meet's Online label: the time a member last used
  Meet (`meet_presence`), shown to others only as "Online" within a few minutes.
- **Crash logs** are declared "when Sentry is configured", and production builds have no Sentry
  DSN today. **Kept** on 2026-12-21, on purpose: the row stays true the day a DSN is added, and
  declaring a type the app may collect is the conservative error.

The privacy policy says all of this from 2026-12-21; it has to be live on the website before the
form goes to review, since Google reads the two together.

**Saved in Play Console on 2026-12-21**, with the owner's approval, as part of build 38's release
(App content → Data safety). Managed publishing is on, so it waits in Publishing overview until it is
sent for review. Against the form published on 2026-12-03, these answers changed and no others:

- **Account creation** (step 2): *Username, password and other authentication* and *OAuth*,
  replacing *Username and other authentication*. Build 38 signs up with an email address and a
  password confirmed by an emailed code, or with Google (`auth_page.dart`); nothing signs in by
  phone.
- **Email address**: Required. App functionality; Account management.
- **Phone number**: Required. App functionality; Fraud prevention, security and compliance;
  Account management.
- **Race and ethnicity** (new): optional, App functionality.
- **Other info**: App functionality added to Fraud prevention, security and compliance.
- **User payment info** (new): Required. App functionality; Fraud prevention, security and
  compliance. A customer types card details into Flutterwave's checkout, which build 38 opens in a
  WebView inside the app (`checkout_webview_page.dart`), and Play counts data a user enters in a
  WebView the app opens [V] (the Data safety form's own text, read 2026-12-21). A provider types the bank or mobile money account to be paid into
  (`payout_accounts`, encrypted, ADR-0007). Suskii's servers never receive a card number or CVV.
- **Purchase history**: Analytics added (RevenueCat's guidance, above); still Required, App
  functionality.
- **App interactions** (new): optional, App functionality.
- **Device or other IDs**: App functionality added (the push token, as written for build 21
  above) to Fraud prevention, security and compliance.

Every type is collected and none is shared. Only call audio is ephemeral, so it is disclosed but not
shown on the listing.

**Changed for 1.6.0 (saved 2026-12-23, goes out with the release).** Meet opens to everyone on
production with this release (OD-82), so **partial deletion is Yes**: a person can delete just their
Meet profile in the app and keep their account. The form then asks for an address about it, which is the
delete-account page: it says how. Nothing else in the form changed:

- Google Cloud Vision, which checks Meet photos from this release on, is one more service provider
  (*Sharing*, below).
- An address typed to find it on the map goes through our server to Google's address lookup, as a
  position already did, and is not stored (`geocode`). Address and precise location are declared.
- A business invites people by email address instead of by phone. The server keeps a keyed fingerprint
  of the address and a masked form, never the address itself. Email address is declared.
- A referral code that pays nothing (OD-85) is not a new kind of data.
- The date of birth is asked before somebody hosts or joins a meet-up too, not only to enter Meet.
  It is declared, and stays *Optional*, because meet-ups are.

Unchanged: nothing is shared, nothing else is ephemeral, data is encrypted in transit, and deletion is
at `https://suskiierrand.com/en/delete-account`. The listing shows "No data shared with third parties"
and links the privacy policy at `/en/legal/privacy`.

**From app 1.7, the ID in one form (ADR-0070, 2026-12-30).** With the switch `kyc.id_details` off, as it
arrives, no answer changes: the kind, the number and the country of an ID are *Other info*, its picture is
*Photos*. **Before that switch goes on**, and after the privacy policy says it:

- **Name** gains *Fraud prevention, security and compliance*: an officer compares the name printed on the ID.
- **Other info** already covers a date of birth. Its reason here gains the one on a provider's ID.

## Overview answers

| Question | Draft answer | Basis |
|---|---|---|
| Does the app collect or share any of the required user data types? | Yes | Below |
| Is all user data encrypted in transit? | Yes | HTTPS only (network security config; Supabase over TLS) |
| Do you provide a way for users to request that their data is deleted? | Yes — in the app, on the web, and at `https://<host>/<locale>/delete-account` | `request_account_deletion`; RB-15 §2 |
| Has the app undergone an independent security review (MASA)? | No | The external penetration test is timeline row 20 |
| Is the app directed at children? | No | Terms set an adult minimum age (counsel, OD-24) |

## Sharing

**Draft answer: no data is "shared"** in Play's sense. Every third party below processes data on
Suskii's behalf (a service provider, which Play does not count as sharing), or receives it because
the user asked for it to be sent (which Play also excludes):

| Recipient | What | Why it is not sharing | Confirm |
|---|---|---|---|
| Payment gateway (Flutterwave / Paystack) | The amount and a reference; card details typed on the gateway's checkout page, which opens in a WebView inside the app (since 2026-12-08); a provider's payout account | Service provider. The card details are declared as collected (*User payment info*, 2026-12-21) because Play counts what a user types in a WebView the app opens; they go to the gateway, never to Suskii's servers | Client, counsel |
| Identity vendor (when contracted) | ID number, document photos, selfie | Service provider for verification | Counsel, once the vendor contract exists |
| The other party to a job | Name, rating, pickup and drop-off, messages, live position during the job | Inherent to the service the user requested | — |
| Whoever a customer sends a trip link to (*Share live trip*, on since 24 December 2026) | The errand's status, the provider's live position and the destination on a map, until the errand ends. No name, phone number, address in words or price (`get_shared_trip`) | User-initiated | — |
| SOS partner (when contracted) | Position and job details during an SOS | User-initiated emergency | Counsel |
| Google Cloud Vertex AI (Ask Suskii) | What the person types, redacted, and the errand so far | Service provider | Counsel: Vertex data-handling terms (ai-design §10) |
| Google Cloud Vision (Suskii Meet, from 1.6.0) | Each Meet photo and its small copy, without the hidden data, a name or an account | Service provider: it looks for nudity and violence, does not keep the photo and does not train on it [V: ADR-0065] | Counsel: the same Google Cloud terms as Vertex AI |
| LiveKit (in-app calls) | The audio of a call while it happens | Service provider; nothing stored | — |

## Data collected

| Category → type | Collected | Optional? | Purposes | Where in the code |
|---|---|---|---|---|
| Personal info → Name | Yes | Required for providers; customers may leave it blank | App functionality; Account management | `profiles.display_name` |
| Personal info → Email address | Yes: every account has one, typed at sign-up or from the Google account (there is no sign-in by phone) | Required (saved 2026-12-21; Optional from 2026-10-25, when phone sign-in existed) | App functionality; Account management | Supabase Auth |
| Personal info → Phone number | Yes, never to sign in. From build 38 every account's own mobile number, typed at sign-up (OD-79, `private.contact_phones`, encrypted); also a business's contact phone, an on-site contact, a provider's mobile money payout number, a phone added when staff open an account | **Required from build 38** (saved 2026-12-21; Optional from 2026-10-25) | App functionality; Fraud prevention, security and compliance; Account management (see *From app 1.6.0* above) | `organizations`, `request_business_details`, `payout_accounts`, Supabase Auth |
| Personal info → User IDs | Yes | Required | Account management | Account id |
| Personal info → Address | Yes (pickup and drop-off descriptions, landmarks, the home address and other saved places) | Required to post an errand | App functionality | `requests`, `saved_places` |
| Personal info → Other info | Yes (a provider's government ID: its kind, its number and the country that issued it, for identity verification; Meet's date of birth, gender and basics) | Optional (the ID number is required for providers; customers are not asked for one) | App functionality; Fraud prevention, security and compliance | `submit_identity`, `kyc` schema, `meet_profiles` |
| Personal info → Race and ethnicity | Yes (Meet's optional ethnicity, stored only with the `meet_sensitive_data` consent) | Optional | App functionality | `meet_profiles.ethnicity` |
| Financial info → Purchase history | Yes (jobs, payments, refunds, tips; from build 38 also Meet plans and boosts bought through Google Play) | Required | App functionality; Analytics | `payments`, ledger; `meet_billing_customers`, RevenueCat |
| Financial info → User payment info | Yes (2026-12-21): card details typed into the gateway's checkout in the app's WebView (they go to Flutterwave, never to Suskii's servers), and a provider's payout bank or mobile money account | Required | App functionality; Fraud prevention, security and compliance | `checkout_webview_page.dart`; `payout_accounts` (encrypted) |
| Financial info → Other financial info | Yes (a provider's earnings balance and withdrawals; the payout account itself is *User payment info* from 2026-12-21) | Optional (providers only) | App functionality | ledger, `withdrawals` |
| Location → Precise location | Yes: a customer's pickup point when they tap "use my location"; an online provider's position every 45 s while the app is open (matching, `heartbeat`); the provider's position when marking arrival and the live trail during an active job; meet-ups' distance sort (not stored); from 1.5.0 the one position the Meet area is computed from (`meet_set_area`; reduced to a cell, the point is not stored), and from 1.6.0 Meet's distance cell about 1 km across (`distance_point`) | Optional — the pickup can be set on the map by hand, a provider may refuse and confirm arrival manually | App functionality; Fraud prevention, security and compliance | `create_request`, `heartbeat`, `set_job_status`, `location_samples` |
| Location → Approximate location | Yes (2026-10-24): the **country** a new account is created in, inferred on the device from the mobile network, the SIM, the time zone or the region setting, with no permission, and sent once at sign-up. `VERIFY-IN-RESEARCH` whether a country-level inference counts as approximate location in Play's definition; declaring it is the conservative answer, and costs nothing because precise location is declared anyway | Required (it decides which country's rules apply) | App functionality | `lib/app/device_country.dart`, `profiles.country_code` |
| Messages → Other in-app messages | Yes (job chat; Ask Suskii, redacted) | Optional | App functionality | `messages`, `ai_messages` |
| Audio → Voice or sound recordings | Yes, **processed ephemerally**: the audio of an in-app call, never stored | Optional | App functionality | `call-token`, LiveKit; `calls` holds metadata only |
| Photos and videos → Photos | Yes (ID documents, receipts, proof of delivery, request photos; Meet profile and status photos and the optional verification selfie) | Required for some steps (KYC, proof) | App functionality; Fraud prevention, security and compliance | storage buckets |
| App activity → App interactions | Yes (Meet's likes, winks, matches, reactions and game answers; the Online label) | Optional | App functionality | Meet tables, `meet_presence` |
| App activity → Other user-generated content | Yes (errand descriptions, ratings and reviews, support tickets, disputes) | Optional per feature | App functionality | various |
| App info and performance → Crash logs | Yes, when Sentry is configured | Collected automatically | Analytics; App functionality | `crash_reporting.dart` (no user id, no request bodies) |
| App info and performance → Diagnostics | Same as crash logs | | | |

**Not collected:** the phone's contact list (trusted contacts are typed in; see above), calendar, SMS, call logs, installed apps, web history, health,
advertising ID, background location. Audio is collected only as a call's live sound (above); Ask Suskii's
voice mode is not built.

**Ephemeral processing:** call audio only; every other item above is stored.

## Declarations elsewhere in App content

- **Precise location** (enforced from 27 Jan 2027 [V] REPORT §10): core function, foreground
  only — matching a request to the nearest online providers (their position while online), the
  customer's pickup point, the arrival check and live tracking during an active job.
- **Account deletion URL**: `https://<host>/en/delete-account`.
- **Target audience and content**: adults; user-generated content with reporting and moderation
  (`reports`, `moderation_cases`).
- **Financial features**: the app takes payments for services through a licensed gateway and
  holds funds until completion — "held", never "escrow" (ADR-0002). Counsel confirms the
  declaration wording with OD-12.
  **Saved 2026-10-25** as *Mobile payments and digital wallets* (the provider's earnings balance
  and withdrawals, and payments held until completion) plus *Rewards, points, frequent flier
  miles, and other incentives* (cash referral rewards and promo codes). It is not *Money transfer*,
  because users cannot send money to each other. Play asked for no documents for either feature.
  This is provisional until counsel answers OD-12. Declaring "no financial features" would have
  certified something untrue.
  **Superseded 2026-10-26: Google rejected that submission** under *Play Console Requirements*.
  Only organisation developer accounts may distribute "financial products and services", and
  Suskii's Play account (Hubert.dev) is a personal one. The declaration now says *My app doesn't
  provide any financial features*. That is accurate for build 20, where no money moves: there is
  no gateway, so nobody can pay, be paid or earn referral cash. Google's Financial Services policy
  defines financial products as those "related to the management or investment of money", so the
  earlier reasoning above overstated what a services marketplace declares. **Before any Play build
  takes payments, the account question in OD-29 must be settled.**
  **2026-12-15: this declaration must change before the in-app build ships** (ADR-0051). Direct
  payment is removed, so the next errands release takes customers' payments through Flutterwave,
  holds them until completion and pays providers out. "No financial features" stops being true
  with that build. The organisation-account half of OD-29 is met: the app moved to the Faberon
  organisation account on 2026-12-04, and the owner and the CI account work in it (builds 36 and
  37 were uploaded from CI on 2026-12-20/21). OD-12 was answered on 2026-12-21 (counsel approved,
  per the owner). Declare the features again (the 2026-10-25 wording above is the starting
  point; counsel confirms it with OD-12) and send the declaration for review with that build, not
  after it. The Data safety rows for payments and payout accounts (*Financial info* above) apply as
  written. The order of the release is RB-08 *Cut-over from direct to in-app*; the declaration
  steps are RB-15 §3.4.
  **2026-12-21: declared again and saved** with build 38, with the owner's approval: *Mobile
  payments and digital wallets* only (payments held until the job is confirmed, providers'
  earnings and withdrawals). Play asked for no documents. *Rewards, points … and other
  incentives* is not declared, because production has promo codes off and a referral rate of 0
  in Nigeria and Rwanda: declare it, and retake IARC, before a cash reward (a rate above 0) or a
  promo code is switched on. Sharing and entering a referral code that pays nothing (OD-85) needs
  neither. It waits in Publishing overview with the build (managed publishing).
