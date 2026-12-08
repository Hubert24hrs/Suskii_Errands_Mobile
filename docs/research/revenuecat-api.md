# RevenueCat: SDK, webhooks and REST API for Suskii Meet VIP

Researched 2026-12-06 against RevenueCat's live documentation and the pub.dev API reference. Scope: one auto-renewing subscription ("Suskii Meet VIP"), sold through Google Play Billing and Apple IAP. The Flutter app uses `purchases_flutter`. The backend runs on Supabase and learns entitlement from the webhook, then confirms it through the REST API.

Tags: `[V]` means verified on the official page cited. `[S]` means secondary (community forum or a search summary). `VERIFY-IN-RESEARCH` means not confirmed. Source numbers such as (S3) point to the list at the end.

## 1. `purchases_flutter`

### Version and requirements

| Item | Value | Tag |
|---|---|---|
| Latest stable | **12.1.0** (`purchases_flutter: ^12.1.0`), published about 2026-12-02 (pub.dev said "4 days ago") | [V] (S1) |
| Flutter / Dart | Flutter **3.41.0+**, Dart **3.11.0+** | [V] (S1, S2) |
| Android | Kotlin **2.1.0+**, `compileSdk` **35+** | [V] (S2) |
| Android minSdk | pub.dev says Android 7.0 (**API 24**). The native Android install page says `minSdk` **23**. Plan for 24, which is the stricter value | [V] (S1, S3); the two sources disagree |
| AGP version | Not stated anywhere | VERIFY-IN-RESEARCH |
| iOS | iOS **13.0+**, Xcode **15.0+**. Paywalls and Customer Center need iOS 15+ | [V] (S1) |
| iOS packaging | The SDK **requires Swift Package Manager**. Flutter 3.44+ enables SPM by default. Flutter 3.41–3.43 need `flutter config --enable-swift-package-manager` on every machine and in CI. Don't add `purchases-ios` separately | [V] (S2) |
| iOS capability | Add the In-App Purchase capability in Xcode | [V] (S2) |
| Android `launchMode` | The purchasing Activity must use `standard` or `singleTop`. Other modes cancel the purchase when Play backgrounds the app. New Flutter projects default to `singleTop` | [V] (S2) |
| Android Paywalls UI | Only when using `purchases_ui_flutter`: `MainActivity` must extend `FlutterFragmentActivity` | [V] (S2) |

**BILLING permission.** RevenueCat's install pages don't mention it [V] (S2, S3). A RevenueCat staff answer says the Play Billing Library dependency adds `com.android.vending.BILLING` automatically [S] (S20). The Play sandbox guide says that if Play Console won't let you create products, you "may need" to add the permission to `AndroidManifest.xml` [V] (S16).

Conclusion: you don't need to add it by hand. VERIFY-IN-RESEARCH: check the merged manifest of the first AAB.

### Dart API (12.1.0)

All of these are static members on `Purchases` [V] (S4).

| Call | Signature and return | Tag |
|---|---|---|
| Configure | `Purchases.configure(PurchasesConfiguration(apiKey)..appUserID = id)` → `Future<void>`. The constructor is `PurchasesConfiguration(String apiKey)`, and `appUserID` is a `String?` setter. Other settable fields include `entitlementVerificationMode`, `purchasesAreCompletedBy`, `store` and `storeKitVersion` | [V] (S4, S7, S8) |
| Platform keys | Pass the public Apple key on iOS and the public Google key on Android | [V] (S7) |
| Log in | `Purchases.logIn(String appUserID)` → `Future<LogInResult>`. `LogInResult` has `created` (`bool`, true if RevenueCat created the customer on this call; not valid on web) and `customerInfo` (`CustomerInfo`) | [V] (S4, S9) |
| Log out | `Purchases.logOut()` → `Future<CustomerInfo>`. Generates a new anonymous ID. `PurchasesErrorCode.logOutWithAnonymousUserError` exists | [V] (S4, S8, S12) |
| Offerings | `Purchases.getOfferings()` → `Future<Offerings>` | [V] (S4) |
| `Offerings` fields | `current` (`Offering?`), `all` (`Map<String, Offering>`), `getOffering(String)` → `Offering?` | [V] (S10) |
| `Offering` fields | `identifier`, `availablePackages` (`List<Package>`), plus convenience getters `monthly` and `annual` (and others), each `Package?` | [V] (S10) |
| `StoreProduct` fields | `identifier`, `price` (`double`), `priceString` (`String`, formatted with currency), `currencyCode`, `title`, `subscriptionPeriod` (`String?`, ISO 8601) | [V] (S10) |
| Purchase | **`Purchases.purchase(PurchaseParams.package(package))` → `Future<PurchaseResult>`**. This is the form RevenueCat's docs use | [V] (S5, S6) |
| Older purchase call | `Purchases.purchasePackage(Package, {...})` → `Future<PurchaseResult>` still exists and isn't marked deprecated. Prefer `purchase` | [V] (S4) |
| `PurchaseResult` fields | `customerInfo` (`CustomerInfo`), `storeTransaction` (`StoreTransaction`) | [V] (S6) |
| Restore | `Purchases.restorePurchases()` → `Future<CustomerInfo>` | [V] (S4) |
| Customer info | `Purchases.getCustomerInfo()` → `Future<CustomerInfo>` | [V] (S4) |
| Listener | `Purchases.addCustomerInfoUpdateListener(CustomerInfoUpdateListener)` → `void`. Remove it with `removeCustomerInfoUpdateListener(...)` | [V] (S4) |
| Getters | `Purchases.appUserID` → `Future<String>` and `Purchases.isConfigured` → `Future<bool>` | [V] (S4) |

**`CustomerInfo`** [V] (S11):
- `entitlements` (`EntitlementInfos`)
- `activeSubscriptions`
- `latestExpirationDate`
- `managementURL`
- `originalAppUserId`
- `subscriptionsByProductIdentifier`
- `requestDate`

**`EntitlementInfos`** [V] (S11):
- `all` and `active`, both `Map<String, EntitlementInfo>` keyed by entitlement id
- `verification` (`VerificationResult`)

**`EntitlementInfo`** [V] (S11):
- `isActive` and `willRenew` (`bool`)
- `periodType` (`PeriodType`: `intro`, `normal`, `trial`, `prepaid`, `unknown`)
- `expirationDate` (`String?`)
- `productIdentifier` (`String`)
- `productPlanIdentifier` (`String?`)
- `store` (`Store`: `appStore`, `macAppStore`, `playStore`, `stripe`, `promotional`, `unknownStore`, `amazon`, `rcBilling`, `paddle`, `testStore`, `externalStore`, `galaxy`)
- `latestPurchaseDate`, `originalPurchaseDate`
- `unsubscribeDetectedAt`, `billingIssueDetectedAt` (`String?`)
- `isSandbox`, `ownershipType`, `verification`

The dates are strings, not `DateTime`.

**Detecting a cancelled purchase** [V] (S5). Catch `PlatformException`, read the code, and stay silent when the user cancelled:

```dart
try {
  final result = await Purchases.purchase(PurchaseParams.package(pkg));
  final vip = result.customerInfo.entitlements.active['vip']?.isActive ?? false;
} on PlatformException catch (e) {
  final code = PurchasesErrorHelper.getErrorCode(e);
  if (code != PurchasesErrorCode.purchaseCancelledError) { /* show error */ }
}
```

Other `PurchasesErrorCode` values worth handling [V] (S12):
- `paymentPendingError`
- `productAlreadyPurchasedError`
- `receiptAlreadyInUseError`
- `networkError`
- `purchaseNotAllowedError`
- `invalidAppUserIdError`

## 2. App user IDs

- IDs are **case-sensitive**, scoped to the whole project, and should be **no longer than 100 characters**. Each user needs a unique ID [V] (S13).
- The docs **don't define an allowed character set**. They block any ID containing `/`, plus a blocklist that includes `anonymous`, `guest`, `unknown`, `0` and `-1` [V] (S13). VERIFY-IN-RESEARCH: the full blocklist.
- Anonymous IDs are generated by the SDK, prefixed `$RCAnonymousID:`, and cached on the device. A reinstall produces a new one [V] (S13).
- Use a **non-guessable random ID such as a UUID v4**. Don't use email addresses (guessability and GDPR), advertising IDs, or a hardcoded string [V] (S13).
  - For us: use the Supabase `auth.users.id` (UUID v4). It is not PII and is what the webhook will carry back.
- Pass the ID either in `configure(..appUserID = uid)` or with `logIn(uid)` after sign-in. Call `logOut()` on sign-out [V] (S13).
- Whether a purchase moves between IDs depends on the project's **transfer behaviour** setting. A purchase can be transferred to an anonymous ID and recovered only by a restore [V] (S13). Exact options: VERIFY-IN-RESEARCH.

## 3. Webhooks

### Authentication

You set an Authorization header value in the dashboard. RevenueCat "will send this header in every request", and the server should verify it "for every notification" [V] (S14).

- There is **no HMAC signature over the body**. Our Edge Function must compare the `Authorization` header in constant time against a secret stored in Vault or Secret Manager.
- The docs list **no source IP addresses** [V] (S14).

### Envelope and event fields

The POST body is `{ "api_version": "...", "event": { ... } }` [V] (S15).

| Field | Notes | Tag |
|---|---|---|
| `id` | Unique event id. **Retries reuse it**, so use it as the dedupe key | [V] (S14, S15) |
| `type` | Event type (see list below) | [V] (S15) |
| `event_timestamp_ms` | When the event was generated. Retries reuse it | [V] (S14, S15) |
| `app_user_id` | Last seen ID | [V] (S15) |
| `original_app_user_id` | First ID the subscriber used | [V] (S15) |
| `aliases` | Every ID the subscriber has used. Search this when looking up the user | [V] (S15) |
| `product_id` | Play products may include a base-plan suffix | [V] (S15) |
| `entitlement_ids` | Array, may be `null`. `entitlement_id` is deprecated | [V] (S15) |
| `period_type` | `TRIAL`, `INTRO`, `NORMAL`, `PROMOTIONAL`, `PREPAID` | [V] (S15) |
| `purchased_at_ms` | Milliseconds since epoch | [V] (S15) |
| `expiration_at_ms` | Milliseconds since epoch, nullable | [V] (S15) |
| `environment` | `SANDBOX` or `PRODUCTION` | [V] (S15) |
| `store` | `AMAZON`, `APP_STORE`, `MAC_APP_STORE`, `PADDLE`, `PLAY_STORE`, `PROMOTIONAL`, `RC_BILLING`, `ROKU`, `STRIPE`, `TEST_STORE` | [V] (S15) |
| `transaction_id` | Store transaction id | [V] (S15) |
| `original_transaction_id` | Transaction id of the original purchase | [V] (S15) |
| `is_family_share` | Always `false` outside the App Store | [V] (S15) |
| `price` | **USD, a double**. Nullable, `0` for trials, negative for refunds | [V] (S15) |
| `currency` | ISO 4217 code, nullable | [V] (S15) |
| `cancel_reason` | `CANCELLATION` only: `UNSUBSCRIBE`, `COMMITMENT_UNSUBSCRIBE`, `BILLING_ERROR`, `DEVELOPER_INITIATED`, `PRICE_INCREASE`, `CUSTOMER_SUPPORT`, `UNKNOWN` | [V] (S15) |
| `expiration_reason` | `EXPIRATION` only: the same values plus `SUBSCRIPTION_PAUSED` | [V] (S15) |
| `new_product_id` | `PRODUCT_CHANGE`, in some cases | [V] (S15) |
| `grace_period_expiration_at_ms` | `BILLING_ISSUE` | [V] (S15) |
| `auto_resume_at_ms` | `SUBSCRIPTION_PAUSED` (Play) | [V] (S15) |
| `transferred_from`, `transferred_to` | String arrays, on `TRANSFER` | [V] (S15) |

`price` is a USD float. Per the money rule, never ledger it; record it as informational only.

Unconfirmed: whether `app_user_id` is present on `TRANSFER` events. VERIFY-IN-RESEARCH.

### Event types

All verified on the event-types page [V] (S15):

- `TEST`
- `INITIAL_PURCHASE`
- `RENEWAL`
- `CANCELLATION` (covers refunds too)
- `UNCANCELLATION`
- `NON_RENEWING_PURCHASE`
- `SUBSCRIPTION_PAUSED`
- `EXPIRATION`
- `BILLING_ISSUE`
- `PRODUCT_CHANGE`
- `SUBSCRIPTION_EXTENDED`
- `REFUND_REVERSED`
- `INVOICE_ISSUANCE` (RevenueCat Billing only)
- `TRANSFER`
- `TEMPORARY_ENTITLEMENT_GRANT` (up to 24 hours during store outages)
- `VIRTUAL_CURRENCY_TRANSACTION`
- `EXPERIMENT_ENROLLMENT`
- `EXPERIMENT_EXPOSURE`
- `PURCHASE_REDEEMED`
- `SUBSCRIBER_ALIAS` (deprecated)
- `PRICE_INCREASE_CONSENT_REQUIRED`
- `PRICE_INCREASE_CONSENT_APPROVED`

### Delivery, retries and timeout

All [V] (S14) unless noted.

- **Success means HTTP 200.** Any other status counts as a failure.
- RevenueCat retries **up to 5 times** with exponential backoff, at about 2.5, 5, 10, 20 and 40 minutes with jitter. That is a window of about 80 minutes, after which it stops. Failed events can be resent manually from the dashboard.
- RevenueCat disconnects after **60 seconds**. The docs recommend responding quickly and deferring the work.
- Delivery is "at least once", so duplicates happen. Processing must be idempotent on `event.id`. The docs say **nothing about ordering**, so don't assume events arrive in order.
- Typical latency is 5–60 seconds. `CANCELLATION` usually arrives within 2 hours.
- RevenueCat has no separate sandbox. One customer can hold both sandbox and production transactions. Each webhook integration can be set to send production events, sandbox events, or both.
- RevenueCat **recommends calling `GET /subscribers` after any webhook**, so the database is always synced from one consistent format.

## 4. REST API for the server-side check

### v1: `GET https://api.revenuecat.com/v1/subscribers/{app_user_id}`

- **Auth:** `Authorization: Bearer <secret key>`. URL-encode `app_user_id` [V] (S17). Secret keys are prefixed `sk_` and must stay on our servers only [V] (S18).
- **It creates the customer if it doesn't exist.** The operation is named "Get or Create Customer" and returns `200` when found, `201` when created [V] (S19).
  - Only call it with IDs taken from a verified webhook or our own `auth.users`, so that probing can't create customers.
- **`X-Platform` header:** optional. Don't send it with a secret key or for informational calls, because it updates `last_seen` [V] (S19).

Response fields [V] (S19). The nested lists come from the response sample; the full schema is on the Customer Info Model page.

- **Top level:** `request_date`, `request_date_ms`, `subscriber`
- **`subscriber`:** `entitlements`, `subscriptions`, `non_subscriptions`, `original_app_user_id`, `first_seen`, `last_seen`, `management_url`, `other_purchases`, `subscriber_attributes` (secret-key calls only)
- **`subscriber.entitlements.<entitlement_id>`:** `expires_date`, `grace_period_expires_date`, `product_identifier`, `purchase_date`
- **`subscriber.subscriptions.<product_id>`:** `store`, `is_sandbox`, `expires_date`, `grace_period_expires_date`, `purchase_date`, `original_purchase_date`, `period_type`, `unsubscribe_detected_at`, `billing_issues_detected_at`, `refunded_at`, `auto_resume_date`, `ownership_type`, `store_transaction_id`

Not confirmed:
- v1 has **no active flag**. Treat an entitlement as active when `expires_date` is null or in the future, or when `grace_period_expires_date` is in the future. RevenueCat's docs don't state this rule here. VERIFY-IN-RESEARCH.
- The v1 rate limit isn't stated. VERIFY-IN-RESEARCH.

### v2: `https://api.revenuecat.com/v2`

- **Auth:** `Authorization: Bearer <v2 secret key>`. **v1 keys don't work on v2.** Create a v2 key in Project settings → API keys and give it per-endpoint permissions [V] (S21). Developer keys (`dk_`) work only on v2 [V] (S18).
- **Get a customer:** `GET /projects/{project_id}/customers/{customer_id}`, permission `customer_information:customers:read`. The response includes `active_entitlements[]`, each with `object: "customer.active_entitlement"`, `entitlement_id` and `expires_at` (milliseconds) [V] (S22). A missing customer is documented as **404** [V] (S22), but the page doesn't say explicitly that this endpoint never creates a customer. VERIFY-IN-RESEARCH.
- **Active entitlements:** `GET /projects/{project_id}/customers/{customer_id}/active_entitlements` (paginated) [V] (S23).
- **Subscriptions:** `GET /projects/{project_id}/customers/{customer_id}/subscriptions`, permission `customer_information:subscriptions:read` [V] (S23). Each item has:
  - `status`: `trialing`, `active`, `expired`, `in_grace_period`, `in_billing_retry`, `paused`, `unknown`, `incomplete`
  - **`gives_access`** (bool), which the docs say to use when deciding access
  - `auto_renewal_status`
  - `store` (e.g. `app_store`, `play_store`)
  - `environment` (`production` or `sandbox`)
  - `current_period_ends_at` (milliseconds)
  - `product_id`
- **Rate limit:** Customer Information endpoints allow **480 requests per minute per key**. A `429` carries `Retry-After` in seconds and `backoff_ms` in the body. Responses carry `RevenueCat-Rate-Limit-Current-Usage` and `-Limit` headers [V] (S21).
- **v1 or v2?** The docs don't say v1 is deprecated and don't name v2 as the recommended choice [V] (S17, S21). The webhook page still points to v1 `GET /subscribers` [V] (S14).
  - Recommendation (ours, not RevenueCat's): use **v2 `GET …/subscriptions`**. It gives an explicit `gives_access` and `environment`, it doesn't create customers on read, and its key is permission-scoped.
  - Keep v1 as a fallback only.

## 5. Owner checklist (store setup)

1. **RevenueCat project.** Add a Play Store app and an App Store app. Copy each app's public SDK key from Project settings → API keys. The prefixes are `goog_` and `appl_` [S] (S24); RevenueCat's docs show a `goog_…` sample [V] (S25). Create a **v2 secret key** (`sk_…`) with read permissions on customers and subscriptions [V] (S18, S21). It goes into Supabase secrets, never into the app.
2. **Google Play service account** (S26):
   - Enable the Google Play Android Developer API, the Developer Reporting API and Pub/Sub in a GCP project.
   - Create a service account with the Pub/Sub Editor and Monitoring Viewer roles and download its JSON key.
   - Invite the service account in Play Console → Users and permissions. Grant: view app info, view financial data, manage orders and subscriptions, manage store presence.
   - Upload the JSON to RevenueCat.
   - **New credentials can take up to 36 hours to work** [V].
3. **Play real-time developer notifications** (S27):
   - In RevenueCat → Google Play app settings, click "Connect to Google" and copy the topic ID.
   - In Play Console → Monetize → Monetization setup, paste the topic and choose "Subscriptions, voided purchases, and all one-time products".
   - Click "Send test notification" and confirm "Last received" updates in RevenueCat.
   - If it fails, grant `google-play-developer-notifications@system.gserviceaccount.com` the Pub/Sub Publisher role [V].
4. **App Store Connect** (S28):
   - Generate an **In-App Purchase key (.p8)** under Users and Access → Integrations → In-App Purchase. Upload it to RevenueCat with the **Issuer ID** and keep the filename `SubscriptionKey_XXXXXXXXXX.p8`.
   - This key is required for every App Store app. With SDK v5+ (StoreKit 2), transactions fail to record without it [V].
   - The app-specific shared secret wasn't on this page. VERIFY-IN-RESEARCH.
   - So were App Store Server Notifications to RevenueCat and the Paid Apps agreement. VERIFY-IN-RESEARCH.
5. **Products** (S29):
   - **Play:** a subscription with a base plan. RevenueCat's product id is `<subscription_id>:<base_plan_id>` [V].
   - **Apple:** an auto-renewable subscription inside a subscription group. Details: VERIFY-IN-RESEARCH (S30).
6. **Entitlement:**
   - Product catalog → Entitlements → **+ New entitlement**, id `vip`.
   - **Attach** both store products [V] (S31).
7. **Offering:** create one with a package (for example monthly) that holds both products, and make it current. See the Offerings overview (S31).
8. **Webhook:** in RevenueCat → Integrations → Webhooks:
   - URL: our Edge Function.
   - Authorization header value: a long random secret.
   - Environment: sandbox for dev and staging, production for production [V] (S14).
9. **Sandbox testing**:
   - **Play** (S16): add the tester to Play Console → License testing, upload a signed AAB to a **closed track** (no rollout needed), and have the tester opt in through the opt-in URL, or products won't load. Monthly renews every 5 minutes, up to 6 renewals [V].
   - **Apple** (S32): create testers in App Store Connect → Users and Access → Sandbox Testers. On iOS 18+, sign in at Settings → Developer → Sandbox Apple Account. Monthly renews every 5 minutes in sandbox and daily in TestFlight [V].

## Sources

- S1: https://pub.dev/packages/purchases_flutter
- S2: https://www.revenuecat.com/docs/getting-started/installation/flutter
- S3: https://www.revenuecat.com/docs/getting-started/installation/android
- S4: https://pub.dev/documentation/purchases_flutter/latest/purchases_flutter/Purchases-class.html
- S5: https://www.revenuecat.com/docs/getting-started/making-purchases
- S6: https://pub.dev/documentation/purchases_flutter/latest/models_purchase_params/PurchaseParams-class.html, https://pub.dev/documentation/purchases_flutter/latest/models_purchase_result/PurchaseResult-class.html
- S7: https://www.revenuecat.com/docs/getting-started/configuring-sdk
- S8: https://pub.dev/documentation/purchases_flutter/latest/models_purchases_configuration/PurchasesConfiguration-class.html
- S9: https://pub.dev/documentation/purchases_flutter/latest/purchases_flutter/LogInResult-class.html
- S10: https://pub.dev/documentation/purchases_flutter/latest/models_offerings_wrapper/Offerings-class.html, …/models_offering_wrapper/Offering-class.html, …/models_store_product_wrapper/StoreProduct-class.html
- S11: https://pub.dev/documentation/purchases_flutter/latest/models_customer_info_wrapper/CustomerInfo-class.html, …/models_entitlement_infos_wrapper/EntitlementInfos-class.html, …/models_entitlement_info_wrapper/EntitlementInfo-class.html, …/models_entitlement_info_wrapper/PeriodType.html, …/models_store/Store.html
- S12: https://pub.dev/documentation/purchases_flutter/latest/purchases_flutter/PurchasesErrorCode.html
- S13: https://www.revenuecat.com/docs/customers/identifying-customers
- S14: https://www.revenuecat.com/docs/integrations/webhooks
- S15: https://www.revenuecat.com/docs/integrations/webhooks/event-types-and-fields
- S16: https://www.revenuecat.com/docs/test-and-launch/sandbox/google-play-store
- S17: https://www.revenuecat.com/docs/api-v1
- S18: https://www.revenuecat.com/docs/projects/authentication
- S19: https://www.revenuecat.com/docs/api-v1/customers
- S20: https://community.revenuecat.com/general-questions-7/billing-permissions-is-not-being-added-after-building-3436 (community, [S])
- S21: https://www.revenuecat.com/docs/api-v2
- S22: https://www.revenuecat.com/docs/api-v2/customer
- S23: https://www.revenuecat.com/docs/api-v2/customer/resources
- S24: https://community.revenuecat.com/sdks-51/should-i-save-google-apikey-in-my-client-app-3340 (community, [S])
- S25: https://www.revenuecat.com/docs/api-v2/app
- S26: https://www.revenuecat.com/docs/service-credentials/creating-play-service-credentials
- S27: https://www.revenuecat.com/docs/platform-resources/server-notifications/google-server-notifications
- S28: https://www.revenuecat.com/docs/service-credentials/itunesconnect-app-specific-shared-secret/in-app-purchase-key-configuration
- S29: https://www.revenuecat.com/docs/getting-started/entitlements/android-products
- S30: https://www.revenuecat.com/docs/getting-started/entitlements/ios-products (not read)
- S31: https://www.revenuecat.com/docs/getting-started/entitlements
- S32: https://www.revenuecat.com/docs/test-and-launch/sandbox/apple-app-store
