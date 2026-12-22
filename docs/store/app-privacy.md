# App Store — App Privacy (draft)

Answers derived from the code on 2026-09-28. Status: **draft, for the client and counsel**. They
must match `apps/mobile/ios/Runner/PrivacyInfo.xcprivacy`, which lists the same types.

**Tracking:** No. The app does not link data with third-party data for advertising, does not
share it with data brokers, and has no advertising SDK. `NSPrivacyTracking` is false and there are
no tracking domains.

## Data linked to the user

| App Store category → type | Used for | Privacy manifest key |
|---|---|---|
| Contact Info → Name | App Functionality | `NSPrivacyCollectedDataTypeName` |
| Contact Info → Email Address | App Functionality | `NSPrivacyCollectedDataTypeEmailAddress` |
| Contact Info → Phone Number | App Functionality | `NSPrivacyCollectedDataTypePhoneNumber` |
| Contact Info → Physical Address | App Functionality | `NSPrivacyCollectedDataTypePhysicalAddress` |
| Location → Precise Location | App Functionality | `NSPrivacyCollectedDataTypePreciseLocation` |
| Location → Coarse Location (the country inferred from the time zone and region at sign-up, 2026-10-24; `VERIFY-IN-RESEARCH` whether a country counts) | App Functionality | `NSPrivacyCollectedDataTypeCoarseLocation` |
| User Content → Photos or Videos | App Functionality | `NSPrivacyCollectedDataTypePhotosorVideos` |
| User Content → Customer Support | App Functionality | `NSPrivacyCollectedDataTypeCustomerSupport` |
| User Content → Other User Content | App Functionality | `NSPrivacyCollectedDataTypeOtherUserContent` |
| Identifiers → User ID | App Functionality | `NSPrivacyCollectedDataTypeUserID` |
| Financial Info → Other Financial Info | App Functionality | `NSPrivacyCollectedDataTypeOtherFinancialInfo` |
| Purchases → Purchase History | App Functionality | `NSPrivacyCollectedDataTypePurchaseHistory` |
| Other Data → Other Data Types (government ID number) | App Functionality | `NSPrivacyCollectedDataTypeOtherDataTypes` |

"Fraud prevention and security" is not one of App Store Connect's purposes in the same way as on
Play; identity and location checks are reported under App Functionality. `VERIFY-IN-RESEARCH`
against App Store Connect's purpose list on the day.

### Suskii Meet (app 1.5.0, 2026-12-01)

Meet v5 adds data to types already declared above, plus one new type. Answer them when the iOS
build carries Meet; until then the iOS answers stay as they are. `PrivacyInfo.xcprivacy` changes in
the same pull request as the iOS Meet build (Kimi's path).

| App Store category → type | Used for | What |
|---|---|---|
| Contact Info → Name | App Functionality | The Meet first name |
| Location → Coarse Location | App Functionality | The Meet area: a cell about 5 km across and the nearest city; others see a distance band |
| User Content → Photos or Videos | App Functionality | Meet profile and status photos; the optional verification selfie, deleted 30 days after the decision |
| User Content → Other User Content | App Functionality | Bio, prompts, statuses, game answers, Meet chat |
| Usage Data → Product Interaction | App Functionality | Likes, winks, matches, reactions (**new type**: `NSPrivacyCollectedDataTypeProductInteraction`) |
| Sensitive Info → Sensitive Info | App Functionality | The optional "show me" preference, which can imply sexual orientation (OD-38). This replaces "sensitive info: not collected" below once Meet ships on iOS |
| Other Data → Other Data Types | App Functionality | Date of birth (age check), optional gender |

Each Meet photo is checked before anyone else sees it, by our own checks and by Google Cloud Vision,
which works for Suskii; a person looks at one the check stops or could not look at (ADR-0065). That
changes no answer.
The age rating stays 18+: Meet is a dating feature with user-generated content and messaging
between strangers (`VERIFY-IN-RESEARCH` the exact questions against App Store Connect's age
rating form on the day).

## Data not linked to the user

| Category → type | Used for | Note |
|---|---|---|
| Diagnostics → Crash Data | App Functionality | Sentry, only when a DSN is configured; events carry no user and no request bodies (`crash_reporting.dart`) |

## Not collected

Health, fitness, contacts, browsing and search history, audio, sensitive info (as Apple defines
it), device identifiers, advertising data. **When the identity vendor's selfie check ships**, add
biometric processing to the policy and re-answer this (Apple treats face data as sensitive).

## Required reason APIs

The app's own code reads `UserDefaults` through `shared_preferences` (reason `CA92.1`, its own
data). Each plugin ships its own privacy manifest for the APIs it uses.
