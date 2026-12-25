# Flutterwave v3: facts verified from the official docs (2026-12-05)

Read in a normal browser session on developer.flutterwave.com (automated fetchers get a bot check).
Sources: the v3 doc pages in Markdown (`/docs/<page>.md`, "Last updated 13 September 2026") and the
machine-readable spec `https://developer.flutterwave.com/api/v3/openapi.json`. Everything in this
section is **[V]** and supersedes the matching items in the research notes below.

| Topic | Fact | Source |
|---|---|---|
| Hosted checkout | `POST https://api.flutterwave.com/v3/payments`; fields `tx_ref` (**must be unique per transaction**), `amount`, `currency` (defaults to NGN), `redirect_url`, `customer` (**`email` is required**; `name`, `phonenumber` optional), optional `session_duration` (minutes, **max 1440**) and `max_retry_attempt` (both only inside `configurations`: see *25 December 2026* below), `customizations` (`title`, `logo`, `description`), `meta`, `payment_options`. Response `data.link`, e.g. `https://checkout.flutterwave.com/v3/hosted/pay/flwlnk-…` | `/docs/collections-inflow/flutterwave-standard` |
| `payment_options` | Works only if "Disable preferred payment methods" is **off** in the dashboard's Business preferences | same |
| Redirect | Flutterwave redirects to `redirect_url` with `status`, `tx_ref` and `transaction_id` query parameters; the server must always verify the final state | same |
| Verification | Check: the reference matches ours, `status` is `successful`, the currency is as expected, the amount is **≥** what we expect | `/docs/transaction-verification` |
| Verify endpoints | `GET /v3/transactions/:id/verify` and `GET /v3/transactions/verify_by_reference?tx_ref=…`. `data` carries `id`, `tx_ref`, `flw_ref`, `amount`, `currency`, `charged_amount`, `app_fee`, `merchant_fee`, `status`, `payment_type` | OpenAPI |
| Amount units | **Major units as JSON numbers** (`"amount": 1000`, `"app_fee": 14`, transfer `"fee": 10.75`) | OpenAPI examples |
| Webhook signature (v3) | If a *secret hash* is set on the dashboard, every webhook carries it in a header **`verif-hash`**; check it is present and equal. No HMAC on v3 (`flutterwave-signature` does not appear on the v3 page) | `/docs/webhooks` |
| Webhook delivery | Must answer **200**; anything else, including 3xx, is a failure. Times out after **60 s**. With retries enabled on the dashboard: **3 retries, 30 minutes apart**. Flutterwave recommends signature verification over strict IP allowlisting | same |
| Webhook events | `charge.completed` (`data.status` `successful`/`failed`, `data.id`, `data.tx_ref`, `data.flw_ref`, `data.amount`, `data.currency`, `data.app_fee`) and `transfer.completed` (`data.id`, `data.reference`, `data.status` `SUCCESSFUL`/`FAILED`, `data.amount`, `data.fee`, `data.complete_message`). **No delivery id**: de-duplicate on `event` + `data.id` + `data.status` | same |
| Resend | `POST /v3/transactions/:id/resend-hook` | OpenAPI |
| Transfers | `POST /v3/transfers` with `account_bank`, `account_number`, `amount`, `narration`, `currency`, `reference`, `callback_url`, `debit_currency` (+ `beneficiary_name` for mobile money). Response `data.id`, `data.fee`, `data.status` = `NEW`; final state by `transfer.completed` or `GET /v3/transfers/:id`. Fee lookup `GET /v3/transfers/fee` | OpenAPI; `/docs/payout-outflow/*` |
| Transfer IP allowlist | The payout introduction tells merchants to **whitelist the IP addresses of the servers that make Transfer API calls** | `/docs/payout-outflow/introduction` |
| Mobile money payouts | `account_number` is the phone number **with country code**, `account_bank` is the operator code, `beneficiary_name` is required. Rwanda (RWF): **`MPS`, `MTN`** | `/docs/payout-outflow/mobile-money-transfer` |
| Test transfers | Reference ending `_PMCK` succeeds after 10 min; `_PMCK_ST_F` fails; append `DU_{minutes}` to change the delay (`_PMCKDU_1`, `_PMCK_ST_FDU_1`) | `/docs/testing` |
| Test cards | Published on `/docs/testing` (PIN, 3DS, AVS, NoAuth variants; OTP `12345`, PIN `3310`) | `/docs/testing` |
| Account resolve | `POST /v3/accounts/resolve` `{account_number, account_bank}` → `data.account_name` | OpenAPI |
| Banks | `GET /v3/banks/:country` → `data[]` of `{id, code, name}` | OpenAPI |
| Refunds | `POST /v3/transactions/:id/refund` `{amount}` (amount optional per example; `"50"` as a string in the example) → `data.id`, `data.amount_refunded`, `data.status` (`completed` in the example; the list endpoint shows `pending-momo`). List: `GET /v3/refunds`. Also `POST /v3/charges/:flw_ref/refund` | OpenAPI |
| Balances | `GET /v3/balances`, `GET /v3/balances/:currency` | OpenAPI |

Still `VERIFY-IN-RESEARCH` after this pass: how RWF decimals are treated (we send whole numbers, exponent 0);
whether account resolve covers Rwanda (assumed Nigeria only); the refund status list beyond
`completed`/`pending-momo`; whether the transfer IP allowlist is enforced in **test** mode; the exact
`payment_options` value for Rwanda mobile money (`mobilemoneyrwanda`, from the PHP SDK, [S]).

## Observed on staging in test mode (2026-12-07)

A real errand on staging, the customer on a phone and the provider on the PC, with the test secret
key set by `supabase/tools/set_flutterwave_keys.py`. Everything here is **[V, observed]** for **this
merchant account in test mode**; live mode may differ and is unauthorised.

| Topic | Observed | Settles |
|---|---|---|
| Hosted checkout link | `data.link` is on `https://checkout-v2.dev-flutterwave.com/v3/hosted/pay/<id>`, not the `checkout.flutterwave.com/…/flwlnk-…` form the docs show. The page says the account is in test mode and that every transaction is mocked | — |
| Mocked bank transfer | Choosing Bank Transfer on the hosted page completes the payment by itself, with no app or bank involved, within seconds | — |
| Webhook signature | The `charge.completed` delivery carried **`verif-hash` equal to the dashboard's secret hash**, and nothing else was needed: `payments-webhook` accepted it (`webhook_events.signature_valid = true`) | Open item 1 |
| Webhook payload | `event` = `charge.completed`, `data.status` = `successful`, `data.payment_type` = `bank_transfer`; verification by reference then confirmed the amount and currency and the payment went to `held` | — |
| `payment_options` | **No visible effect.** With the country set to send `ussd` alone, the page still offered Bank Transfer, Card, USSD and Bank and opened on Bank Transfer. That is consistent with the dashboard's "preferred payment methods" setting overriding the request (row above), but the dashboard setting was not checked. Our code therefore does not claim to preselect a method: the customer picks on Flutterwave's page. **Superseded:** in test mode the list counts since that switch was turned off (2026-12-11); see the next section. In live mode it has been off since 2026-12-22, and no live page has shown yet whether the list counts there | Part of open item 3 |
| Transfer IP whitelist | **Enforced in test mode.** `POST /v3/transfers` from a Supabase Edge Function returned HTTP 400 with a message about IP whitelisting (the adapter reduces it to `gateway_ip_not_allowed`). Checkout creation and verification from the same function worked. Account resolve and the bank list were not tried from a function | Open item 9; see ADR-0039 |

The test-mode Transfer API therefore needs the same fixed-address relay as live (ADR-0039), and the
staging country pack pays out through the console provider until it exists.

---

## Tried on the test checkout, 25 December 2026

The hosted page with different `payment_options`, one fresh errand for each. **[V, observed]** in test
mode on this merchant account. The live page has not been looked at with these lists. What our code does
with it: ADR-0068.

| Tried | What happened |
|---|---|
| Any list with `banktransfer` in it, in five different orders | Opens on **Bank Transfer**, with *Change payment method* (Bank Transfer, Card, USSD), wherever it stands in the list |
| `card,ussd` and `ussd,card` | Opens on **the first of the two**; *Change payment method* offers Card and USSD |
| `card` alone | Card, and no *Change payment method* |
| `mobilemoneyrwanda,card` and `card,mobilemoneyrwanda` | Both open on **Mobile Money**, with *Change payment method* |
| A card attempt left at the one-time code, then a bank transfer on the same page | `verify_by_reference` said pending while nothing was paid, then gave the **paid** transfer |
| A card declined for insufficient funds, then a bank transfer on the same page | `verify_by_reference` gave the **paid** transfer. We asked only after both |
| A bank transfer begun, the page opened again, a card declined, then the transfer paid | `verify_by_reference` gave the **paid** transfer, although the card was the newer attempt |
| A card declined, and nothing else | `verify_by_reference` said failed. The page stayed open: a USSD payment on it went through, and `verify_by_reference` then gave that one |
| A bank transfer paid, then a card on the same page | **Both went through**: two paid transactions with one `tx_ref`. Which of them the lookup by reference gives was not asked |
| While the page shows an account number or a USSD code | The other ways are grey. Leaving the page and opening the link again frees them |
| *Cancel* on the page | Asks "Are you sure you want to cancel this payment?", then goes to `redirect_url` with `status=cancelled`. Our payment stays pending: the return proves nothing |
| The page's clock | 15 minutes, starting again each time the page is opened. The `session_duration` we send at the top level has no effect |

Read the same day in the documentation, and not tried:

- `session_duration` and `max_retry_attempt` belong in a `configurations` object. At the end of the time the page closes, goes to `redirect_url`, and the unfinished attempt counts as failed. [V] — [Flutterwave Standard](https://developer.flutterwave.com/docs/collections-inflow/flutterwave-standard). We leave it: ours is a window of 30 minutes, and with a clock that starts again a longer one could take money after it.
- Retries of a webhook have to be switched on in the dashboard (*Settings*, *Webhooks*, "Check all the boxes and save your Settings"). Then three more, 30 minutes apart, and only HTTP 200 counts. [V] — [Webhooks](https://developer.flutterwave.com/docs/webhooks). `charge.completed` is sent for a failed charge as well.
- A payment link can be switched off: `POST /v3/payments/link/disable` with `{"link": "<data.link>"}`. [V] — same page. Not used.
- What two links with one `tx_ref` do is not documented, so we never make a second one for a payment.
- A refund below NGN 100 or KES 10 is refused, and card refunds do not work in test mode. [V] — [Refunds](https://developer.flutterwave.com/v3.0.0/docs/refunds)

---

## Settlement, balances and fees (read 2026-12-22 on flutterwave.com's support pages and in the live dashboard)

- **When the money is usable** [V]: a local payment in Nigeria or Rwanda settles the **next business day**, an international card after five. Weekends and public holidays do not count: Friday's payment settles on Monday. — [settlement schedule](https://flutterwave.com/ng/support/payments/settlement-schedule)
- **Two balances per currency** [V]: the *collection* balance is money received and not usable yet; the *payout* balance (the API's `available_balance`) is what a transfer takes from. With "settle to payout balance" a settlement lands there by itself, one balance for each currency. — [settle to payout balance](https://flutterwave.com/ng/support/payments/manual-settlements), [one balance per currency](https://flutterwave.com/ng/support/payments/settlement-in-different-currencies)
- **So a transfer can come before its own money.** A job is payable 24 hours after it is confirmed; over a weekend its payment has not settled by then, and a transfer is refused for want of balance although the books are right (audit 2026-12-22, D16). `GET /v3/balances/{currency}` answers "No wallet found for specified currency" before the first payment in that currency.
- **Adding money** [V]: naira by bank transfer from the dashboard; any other currency only by moving it from another Flutterwave balance. — [top up](https://flutterwave.com/ng/support/payments/top-up-your-available-balance)
- **What a transfer costs us** [V]: naira ₦10 up to 5,000, ₦25 up to 50,000, ₦50 above. Rwanda **RWF 500 for each mobile money transfer**, RWF 2,000 to a bank. — [transfer fees](https://flutterwave.com/ng/support/pricing/pricing-for-transfers-and-payouts). On a small job in Rwanda that is more than our commission, which is why OD-90 keeps a question open for the day Flutterwave pays there.
- **Refunds** [V]: a card refund reaches the customer in 3 to 15 business days, a bank-transfer refund in 24 to 48 business hours. "Allow partial refunds" is a setting of the live account and was off: a partial refund would have been refused. On since 2026-12-22.
- **The live account, read after a reload on 2026-12-22:** activated, all nine onboarding steps approved; cards, bank transfer and USSD in Nigeria and mobile money in Rwanda switched on; fees charged to the merchant (ADR-0034); preferred payment methods off; collections by API and checkout; transfers "via API only"; settlement to the payout balance; no payout rules.
- **Not opened for this account yet:** the Balances and Transfers pages answer that compliance approval is required, and adding money by bank transfer answers that the account is not approved to use the feature. Whether a transfer by API works is therefore unknown until one is made. Support was asked on 2026-12-22; until they have opened it, providers are paid by hand (OD-89, ADR-0066, RB-04).
- **The first live payment, seen on 2026-12-23** [V]: NGN 1,575 by bank transfer from the app. The hosted page names the business by its registered name, not by the app's; it adds no fee and leaves about a quarter of an hour. Its button makes a one-time account at Flutterwave MFB in the company's name, valid for one hour. The money was confirmed three and a half minutes after the payment was started, by a signed webhook that was processed at the first try. **The fee was NGN 31.50, exactly 2%**, charged to us.
- **The account name check works live** (`accounts/resolve`, seen 2026-12-23): the bank's own name for the account replaced the typed one.
- **The live mobile money page in Rwanda opens** [V], seen on 2026-12-23 from the app; nobody paid. It names the business by its registered name, asks for the total the app showed (RWF 1,575, no fee added), for a phone number, and gives a quarter of an hour. Left alone, our payment closed by itself after thirty minutes.
- **Unproven on the live account:** a card, a refund, a mobile money payment in Rwanda, any transfer.

---

# Flutterwave API (v3) — research for the server-side adapter

Researched 2026-12-05 for the `payments-webhook` / `payments-worker` Flutterwave adapter (NGN, RWF).

## How this was researched, and why most items are not [V]

- **developer.flutterwave.com, flutterwave.com, support.flutterwave.com and flutterwavedoc.readme.io all refuse automated clients** (HTTP 403 behind a "Performing security verification" bot challenge), tried with WebFetch, curl and the built-in browser. Bot-detection was not bypassed, and Wayback Machine copies could not be fetched either. **None of the official prose docs could be read directly.**
- The official source that could be read is **Flutterwave's own GitHub SDKs**, cloned at these commits:
  - Node-v3 `537f9f4455f922a879e4f088cf0f596621c3517c` (2026-06-17)
  - PHP-v3 `1011c34b4015628fd9eefb081fe46b77f5fad2d6` (2026-08-04)
  - Java-v3 `bdd2f5055155dbd2449ca34591938c88ca202912` (2025-05-21)

  Facts from these files are tagged **[V]**, with a GitHub URL pinned to the commit. They show the SDK authors' view of the API: paths, methods, and sample request and response JSON.
- Facts seen only as **search-engine excerpts of developer.flutterwave.com pages** are tagged **[S-excerpt]** with the page URL. They come from official pages, but they are paraphrased snippets the search tool returned, not text I read. **Treat every [S-excerpt] as `VERIFY-IN-RESEARCH`** until someone with a browser session confirms it on the page.
- Anything not found is tagged **`VERIFY-IN-RESEARCH`**, with what was tried.

Short URL aliases used below:
- `NODE` = `https://github.com/Flutterwave/Node-v3/blob/537f9f4455f922a879e4f088cf0f596621c3517c`
- `PHP` = `https://github.com/Flutterwave/PHP-v3/blob/1011c34b4015628fd9eefb081fe46b77f5fad2d6`
- `JAVA` = `https://github.com/Flutterwave/Java-v3/blob/bdd2f5055155dbd2449ca34591938c88ca202912`

## Summary: verified vs unclear

| Topic | Status |
|---|---|
| Base URL `https://api.flutterwave.com/`, `Authorization: Bearer <secret key>`, the same host for test and live (the key decides) | [V] SDK |
| Endpoint paths and methods for checkout, verification, refunds, banks, resolve, transfers, transfer fee, balances, resend-hook | [V] SDK |
| Verification and transfer response field names | [V] SDK samples |
| Amounts are **major units, as JSON numbers with decimals** (e.g. `app_fee: 1.4`, `amount_settled: 98.6`, `fee: 26.875`) | [V] SDK samples. RWF decimal handling: `VERIFY-IN-RESEARCH` |
| Webhook signature scheme for v3 (`verif-hash` = the plain secret hash) vs v4 (`flutterwave-signature` = HMAC-SHA256) | [S-excerpt] only — **VERIFY** |
| Webhook payload shapes, retry policy, de-duplication id | [S-excerpt], partial — **VERIFY** |
| Test cards, `_PMCKDU_1` transfer mocks | the test card is [V] in an SDK sample; the rest is [S-excerpt] |
| Rwanda payout operator codes | conflicting [S-excerpt] — **VERIFY** |
| Account resolve country coverage (Rwanda?) | **VERIFY**, not found |
| `X-Idempotency-Key` | [S-excerpt] — unclear whether it applies to v3 or only v4 |

---

## 0. Authentication, base URL, v3 vs v4

- [V] The base URL is `https://api.flutterwave.com/`, and requests carry `Authorization: Bearer ${secret_key}` and `Content-Type: application/json` — `NODE/lib/rave.base.js` (lines 15, 58–61).
- [V] "For staging (Test environment), use the TEST API Keys and for production (Live environment), use LIVE API KEYS." The SDK has a single base URL, so test and live use the same host and the key selects the mode — `NODE/README.md` line 62.
- [V] Java SDK endpoint table, all under `https://api.flutterwave.com/v3/...` — `JAVA/src/main/resources/base.properties`.
- [S-excerpt] v4 uses OAuth 2.0 client credentials. The token comes from `https://idp.flutterwave.com/realms/flutterwave/protocol/openid-connect/token` (form fields `client_id`, `client_secret`, `grant_type=client_credentials`), and an example shows `expires_in: 600` — https://developer.flutterwave.com/docs/authentication
- [S-excerpt] On v3's future, a Flutterwave-authored post says "v3 isn't going anywhere". There is a v4 sandbox host `https://developersandbox-api.flutterwave.com`, and a dashboard toggle "Switch to v4 live API keys" — dev.to/flutterwaveeng posts and https://developer.flutterwave.com/docs/environments. These are not Flutterwave's docs site. **VERIFY-IN-RESEARCH**: whether new merchants can still get v3 keys, and whether any deprecation date exists.
- Observation: the unversioned `developer.flutterwave.com/docs/*` pages now appear to be the **v4** docs, and v3 lives under `/v3.0.0/docs/*` or `/v3.0/docs/*` (see the search-result URLs throughout). The merchant's `FLWPUBK_TEST-…-X` key is v3-style, so use the `/v3.0.0/` pages.

## 1. Standard (hosted) checkout — `POST /v3/payments`

- [V] The PHP SDK posts the payload to `payments` (base `…/v3/`) and returns `$response->data->link` — `PHP/src/Library/Modal.php` `getUrl()` (lines ~185–218).
- [V] The fields the SDK sends, from the inline config, which uses the same names: `tx_ref`, `amount`, `currency`, `country`, `payment_options`, `redirect_url`, `customer{email, phone_number, name}`, `customizations{title, description, logo}`. The standard path also sends `customer.name` — `PHP/src/Library/Modal.php` lines ~126–146.
- [V] The SDK's default `payment_options` list is `account, banktransfer, card, ussd, barter, mpesa, mobilemoneyghana, mobilemoneyfranco, mobilemoneyuganda, mobilemoneyrwanda, mobilemoneyzambia`. The SDK maps `RWF => RW` and `NGN => NG` "supported at checkout" — `PHP/src/Helper/CheckoutHelper.php`.
- [S-excerpt] `redirect_url` is required, and the request goes to `https://api.flutterwave.com/v3/payments` with a Bearer secret key. A `configurations` object holds `session_duration` ("Session timeout in minutes (maxValue: 1440)") — https://developer.flutterwave.com/v3.0/docs/flutterwave-standard-1
- **VERIFY-IN-RESEARCH**:
  - the full required-field list
  - whether `customer.email` is mandatory (every SDK sample sends one; I found no statement)
  - `max_retry_attempt`, which is not found in any SDK or excerpt (likely also under `configurations`, unconfirmed)
  - `meta`
  - `payment_options` valid per country. Whether NG has `card, banktransfer, ussd, account` and RW has `card, mobilemoneyrwanda` is not confirmed for this merchant's account.
  - whether RWF checkout offers cards
- Note [V]: the PHP SDK computes a `payload_hash` = `sha256(amount+currency+email+tx_ref+sha256(secret))` for the inline modal only — `PHP/src/Helper/CheckoutHelper.php`. It is not shown as part of `POST /v3/payments`.

## 2. Redirect after payment

- [S-excerpt] The customer is redirected to `redirect_url` with query params `status`, `tx_ref`, `transaction_id`. On cancel, the redirect carries `tx_ref` and `status=cancelled`, though one excerpt said `failed`, so **VERIFY** the exact value — https://developer.flutterwave.com/v3.0/docs/flutterwave-standard-1
- [V] The SDK's own example verifies before giving value: "#TODO: get the record of the payment from your store or DB and confirm the amount and currency are the same before giving value." — `PHP/examples/endpoint/verify.php`.
- Adapter rule (from the above): the redirect is UX only. Value is given only after server-side verification (§3).

## 3. Transaction verification

- [V] `GET /v3/transactions/{id}/verify` — `NODE/services/transactions/rave.verify.js`; `NODE/documentation/transactions.md` "Verify transaction".
- [V] `GET /v3/transactions/verify_by_reference?tx_ref={tx_ref}` — `NODE/services/transactions/rave.verify-by-txref.js`.
- [V] Response fields, from `NODE/documentation/transactions.md` lines ~482–636:
  - Top level: `status: "success"`, `message: "Transaction fetched successfully"`.
  - `data`: `id`, `tx_ref`, `flw_ref`, `device_fingerprint`, `amount`, `currency`, `charged_amount`, `app_fee`, `merchant_fee`, `processor_response`, `auth_model`, `ip`, `narration`, `status`, `payment_type`, `created_at`, `account_id`, `card{…}`, `meta`, `amount_settled`, `customer{id, name, phone_number, email, created_at}`.
  - Sample values: `"amount": 100, "currency": "NGN", "charged_amount": 100, "app_fee": 1.4, "status": "successful", "amount_settled": 98.6`.
- [V] Top-level `status` (`"success"`) is the API call's status. `data.status` (`"successful"`) is the transaction's — the same file.
- **VERIFY-IN-RESEARCH**:
  - the full enum of `data.status`. Only `successful` appears in the SDK. `failed` and `pending` are expected from the PHP example's "if transaction is pending" text but are not enumerated.
  - the docs' exact checklist (status + amount + currency + tx_ref). The SDK confirms amount and currency only (§2).

## 4. Webhooks

- **(a) `verif-hash`** — [S-excerpt] "If you specify a secret hash, we'll include it in our request to your webhook endpoint, in a header called verif-hash. In the webhook endpoint, check if the verif-hash header is present and that it matches the secret hash you set." The sample compares it directly (no hashing) and returns 401 on mismatch — https://developer.flutterwave.com/docs/webhooks and https://developer.flutterwave.com/v3.0/docs/webhooks
- **(b) `flutterwave-signature`** — [S-excerpt] The v4 webhooks page says Flutterwave HMAC-SHA256-hashes the body with the dashboard secret hash and sends the result in `flutterwave-signature`: "compute the hashed webhook on your webhook server and compare the result with the flutterwave-signature in the header" — https://developer.flutterwave.com/v4/docs/webhooks. Third-party sources only (not official) say the output is base64 over the raw body.
- **Which applies to v3**: the excerpts indicate legacy v3 deliveries use `verif-hash` = the plain secret. **VERIFY-IN-RESEARCH** — confirm on the `/v3.0.0/docs/webhooks` page and with a real sandbox delivery. Safe adapter design: accept `verif-hash` (constant-time compare) and, if present, also check `flutterwave-signature`. Then **always re-verify via §3**, which makes the header check defence-in-depth rather than the only control.
- [V] None of the three SDKs implements webhook signature verification at all (grep for `verif-hash`, `signature`, `hmac`: no matches in Node-v3, PHP-v3, Java-v3, Ruby-v3).
- **Payloads** [S-excerpt] — https://developer.flutterwave.com/v3.0/docs/webhooks:
  - v3 has top-level `event` (e.g. `"charge.completed"`, `"transfer.completed"`) and `"event.type"` (e.g. `"Transfer"`, `"BANK_TRANSFER_TRANSACTION"`), plus `data{ id, tx_ref, flw_ref, amount, status, customer, … }`.
  - v4 uses `type`, a webhook `id` and `timestamp` instead.
  - **VERIFY-IN-RESEARCH**: the full `transfer.completed` `data` block (expected `id`, `reference`, `status`, `amount`, `fee`, by analogy with the §7 transfer object — unconfirmed), and any refund event name.
- **De-duplication key**: v3 has **no documented delivery/event id** in the excerpts (the webhook `id` is v4). Practical key: `(event, data.id)` for charges and `(event, data.id)` or `data.reference` for transfers. **VERIFY-IN-RESEARCH**.
- **Retries** [S-excerpt]: only HTTP 200 counts as acknowledged ("Any other response codes, including 3xx codes, will be treated as a failure"). If retries are enabled on the dashboard, a failed delivery is retried **3 times, 30 minutes apart**. The advice is to respond quickly and queue long work — https://developer.flutterwave.com/docs/webhooks. That is the v4/unversioned page; **VERIFY** for v3. The timeout value was not found.
- [V] Manual resend: `POST /v3/transactions/{id}/resend-hook` → `{"status":"success","message":"hook sent successfully","data":"hook sent"}` — `NODE/services/transactions/rave.resend-hooks.js`, `NODE/documentation/transactions.md`.
- IP allowlist for inbound webhooks: **VERIFY-IN-RESEARCH**. Not found.

## 5. Banks list — `GET /v3/banks/{country}`

- [V] The path is `v3/banks/${country}` — `NODE/services/banks/`. The response is `data: [{ "id": 132, "code": "560", "name": "Page MFBank" }, …]` — `NODE/documentation/banks.md`.
- [V] The SDK comment lists only "NG, GH, KE, UG, ZA or TZ" — `NODE/documentation/banks.md`. **RW is not listed.** Whether `GET /v3/banks/RW` works, and how mobile-money operators appear in it: **VERIFY-IN-RESEARCH**.
- [V] Bank branches: `GET /v3/banks/{id}/branches` — `NODE/services/banks/`.
- [V, observed 2026-12-23, test mode, from an Edge Function] The list can be down on its own: NG, GH, KE
  and RW all answered HTTP 400 `{"status":"error","message":"An error occurred","data":null}`, and
  `GET /v3/balances` answered 400 "NO AUTH CONTEXT FOUND", while transactions, transfers, transfer fees,
  checkout and charge verification worked with the same key. It had worked on 2026-12-14. Their status
  page had an NGN payout incident open since 2026-12-18 under which "recipient account verification may
  be temporarily unavailable" (https://status.flutterwave.com). Live mode was not seen.
- [V] The OpenAPI specification carries a whole answer for Nigeria as its example: 597 banks with their
  codes, digital banks and payment service banks included (OPay `100004`, Kuda `090267`, Moniepoint
  `090405`, PalmPay `100033`), read 2026-12-23. `_shared/payments/nigerian_banks.ts` keeps 593 of them for
  the times when the list does not answer: without a bank to name, a provider cannot be paid at all, by
  hand included.

## 6. Account resolution — `POST /v3/accounts/resolve`

- [V] Request `{"account_number":"0690000032","account_bank":"044"}`, response `{"status":"success","message":"Account details fetched","data":{"account_number":"0690000032","account_name":"Pastor Bright"}}` — `NODE/documentation/misc.md` "Resolve account details"; path in `JAVA/src/main/resources/base.properties` (`ACCOUNT_RESOLVE_ENDPOINT`).
- Country coverage: **VERIFY-IN-RESEARCH**. Every sample is Nigerian (bank 044). I found nothing official saying Rwanda (bank or mobile money) is supported. Assume **NG only** until confirmed. The adapter must handle "not supported" by falling back to collecting `beneficiary_name` from the user.

## 7. Transfers (payouts)

- [V] `POST /v3/transfers` — `NODE/services/transfers/`; `NODE/documentation/transfers.md`.
  - Sample request: `account_bank "044", account_number "0690000040", amount 5500, narration, currency "NGN", reference "akhlm-pstmnpyt-r02ens007_PMCKDU_1", callback_url, debit_currency "NGN"`.
  - Response: `{"status":"success","message":"Transfer Queued Successfully","data":{ id, account_number, bank_code, full_name, created_at, currency, debit_currency, amount, fee, status:"NEW", reference, meta, narration, complete_message, requires_approval, is_approved, bank_name }}`.
- [V] Statuses seen in SDK samples: `NEW`, `FAILED` (with `complete_message`, e.g. `"beneficiary_name is required"` on an `MPS` mobile-money payout). `PENDING` and `SUCCESSFUL` are not in the samples: **VERIFY-IN-RESEARCH**.
- [V] `GET /v3/transfers/{id}` — `NODE/services/transfers/` (`/v3/transfers/${data.id}`).
- [V] `GET /v3/transfers` with filters (sample filter `status`) returns `meta.page_info{total,current_page,total_pages}` — `NODE/documentation/transfers.md`.
- [V] `GET /v3/transfers/fee?currency=NGN&amount=12500` → `data:[{"currency":"NGN","fee_type":"value","fee":26.875}]` — `NODE/documentation/transfers.md`.
- [V] Mobile money payouts use `bank_code "MPS"`, `account_number` = the phone number with country code (e.g. `"256782033409"`, UGX), and a failure with `"beneficiary_name is required"` when it is missing — `NODE/documentation/transfers.md` sample list.
- **Rwanda** [S-excerpt, conflicting]:
  - The current mobile money page lists Rwanda (RWF) with `MPS, MTN`; an older v3.0 page lists `AIRTEL, MTN` — https://developer.flutterwave.com/docs/mobile-money, https://developer.flutterwave.com/v3.0.0/docs/mobile-money
  - The Rwanda bank payout example uses `account_bank "RW040000"`, needs a funded **RWF wallet**, and lists KYC and IP whitelisting as prerequisites — https://developer.flutterwave.com/docs/rwanda-1
  - **VERIFY-IN-RESEARCH**: the exact operator code(s) and required `meta`/`beneficiary_name` fields for RWF.
- **Reference rules**: **VERIFY-IN-RESEARCH** (allowed characters and length not found). The SDK says the reference is "a merchant's unique reference for the transfer, it can be used to query for the status" — `NODE/documentation/transfers.md`. Whether Flutterwave rejects a duplicate reference is not documented in what I could read.
- **Test suffixes** [S-excerpt]: "A transfer with a reference of `dfs23fhr7ntg0293039_PMCKDU_1` will succeed after 1 minute." Transfers to test accounts otherwise "will always remain in a PENDING state" — https://developer.flutterwave.com/v3.0/docs/testing. Failure-simulating suffixes: **VERIFY-IN-RESEARCH**.
- **IP whitelisting / approval** [S-excerpt]: the v3 docs say to whitelist the server IPs that call the transfer API, and the v4 error `220400 IP_WHITELISTING_REQUIRED` exists — https://developer.flutterwave.com/v4.0/docs/common-errors. [V] Transfer objects carry `requires_approval` and `is_approved`, so a dashboard approval flow exists. Whether whitelisting or approval applies **in test mode**: **VERIFY-IN-RESEARCH**. Supabase Edge Functions have no fixed egress IP, which is a real design problem for live payouts if whitelisting is mandatory.

## 8. Refunds

- [V] `POST /v3/transactions/{id}/refund` with body `{"amount": …}` — `NODE/documentation/transactions.md` "Create a transaction refund"; `JAVA/src/main/java/com/flutterwave/services/Transactions.java` `runRefund`.
  - Response: `{"status":"success","message":"Transaction refund initiated","data":{ "id": 8612, "account_id", "tx_id": 5708, "flw_ref": "URF_…", "wallet_id", "amount_refunded": 5000, "status": "completed", "destination": "payment_source", "meta": {"source":"availablebalance"}, "created_at" }}`.
  - `comments` is not in any SDK sample: **VERIFY**.
- [V] Listing: `GET /v3/refunds` (`REFUND_ENDPOINT`) — `JAVA/src/main/resources/base.properties`, `Transactions.java` `Refunds.runGet`. The Java SDK fetches "refund details" with **`GET /v3/transactions/{id}/refund`** (`runGetDetails`). Whether `GET /v3/refunds/{id}` exists: **VERIFY-IN-RESEARCH**.
- [S-excerpt] Refund webhooks are **off by default** ("reach out to the internal team to enable your account to receive webhooks for refunds"). Once enabled, Flutterwave notifies when the refund completes or fails. Refunds take "3-15 working days" — https://developer.flutterwave.com/v3.0.0/docs/refunds
- Refund status enum: only `completed` is seen [V]. Others: **VERIFY-IN-RESEARCH**.

## 9. Balances

- [V] `GET /v3/balances/{currency}` → `{"status":"success","message":"Wallet balance fetched","data":{"currency":"NGN","available_balance":2168880,"ledger_balance":253125.82}}` — `NODE/documentation/misc.md` "Get balances per currency". All balances: `GET /v3/balances`.
- [V] `available_balance` is what transfers are taken from; `ledger_balance` is collected and not settled yet. Before the first payment in a currency the answer is `status: "error"`, "No wallet found for specified currency" (API description, read 2026-12-22). With which HTTP status: **VERIFY-IN-RESEARCH**; the adapter reads the words on any answer that is a clear refusal.
- [V] A payment reaches the available balance on the **next business day**; weekends and public holidays do not count, and international cards take five business days (help centre, settlement schedule and settlement in different currencies, read 2026-12-22). There is one balance for each currency.
- [V] The highest transfer fees are NGN 50 and RWF 2,000 (price page, read 2026-12-22). The adapter allows for 7.5% VAT, which the sample fee of 26.875 in §7 carries, and NGN 50 of stamp duty; and for 18% VAT in Rwanda. Whether the stamp duty and Rwanda's VAT are taken from the balance is [A].
- What the endpoint answers in test mode: **VERIFY-IN-RESEARCH**. If a test account has no balance, its payouts wait like real ones.

## 10. Test mode

- [V] SDK sample card `5531886652142950`, CVV `564`, expiry month `09` — `NODE/documentation/collections.md` "Card Collections". The SDK sample uses year `21`.
- [S-excerpt] Testing page: Mastercard PIN card `5531886652142950`, `09/32`, CVV `564`, PIN `3310`, OTP `12345`. Insufficient funds: `5258585922666506` (Mastercard), `5640007065275380` (Afrigo). Test bank account Access Bank `044` / `0690000031`, OTP `12345` — https://developer.flutterwave.com/v3.0/docs/testing
- [V] Rwanda mobile money charge (direct charge, not hosted): "OTP on staging (TEST MODE) is `123456`" — `NODE/documentation/collections.md` "Rwanda mobile money".
- Test mobile-money numbers for RW, a failed-transfer mock, and a successful-card-without-auth card: **VERIFY-IN-RESEARCH**.

## 11. Rate limits, idempotency, errors

- [S-excerpt] Exceeding limits returns HTTP **429**. No numeric limit is published; back off with retries — https://developer.flutterwave.com/docs/rate-limit (the v4/unversioned page).
- [S-excerpt] `X-Idempotency-Key` request header on POST. A replay returns the original response with `X-Idempotency-Cache-Hit: true` — https://developer.flutterwave.com/docs/idempotency. **Whether v3 endpoints honour it is VERIFY-IN-RESEARCH**: the page is unversioned (v4) and no v3 SDK sends it (grep: no matches).
- De-duplication on `tx_ref` (checkout) and `reference` (transfer): **VERIFY-IN-RESEARCH**. Not documented in anything readable. The adapter must not rely on Flutterwave to de-duplicate. Look up by `tx_ref` (§3) or `reference` before retrying a create.
- [V] The error envelope uses `status: "error"` plus `message`. The Node SDK branches on `body.status === 'error'` and logs `body.code || 'API_ERROR', body.message` — `NODE/lib/rave.base.js` `_makeRequest`. Whether there is a `data` field (often `null`) and a `code`: **VERIFY-IN-RESEARCH**.

## Open VERIFY-IN-RESEARCH list (needs a human with a browser, or a sandbox call)

1. The v3 webhook header scheme: `verif-hash` plain compare vs `flutterwave-signature` HMAC (and its encoding and input bytes). Confirm with one real sandbox delivery. **Settled 2026-12-07: a real test-mode delivery carried `verif-hash` = the secret hash** ("Observed on staging" above).
2. The v3 webhook de-duplication id, the full `transfer.completed` and refund payloads, the timeout, and inbound IPs.
3. `POST /v3/payments` required fields, whether `customer.email` is mandatory, `max_retry_attempt`, and `payment_options` for RW.
4. RWF decimal handling (whether a fractional RWF amount is rejected or rounded).
5. `GET /v3/banks/RW` and how Rwanda mobile-money operators are represented.
6. Account-resolve country coverage (Rwanda).
7. Rwanda payout `account_bank` codes (`MPS` vs `MTN`/`AIRTEL` vs `RW040000`) and required fields.
8. The transfer reference format, duplicate behaviour, the full status enum, and failure-simulating test suffixes.
9. Whether IP whitelisting and transfer approval apply in test mode (and the Edge Function egress-IP problem for live). **Whitelisting: settled 2026-12-07, it applies in test mode** ("Observed on staging" above, ADR-0039). Transfer approval: still open.
10. `GET /v3/refunds/{id}` vs `GET /v3/transactions/{id}/refund`, the refund status enum, and `comments`.
11. Whether `X-Idempotency-Key` is honoured on v3.
12. Whether v3 keys remain issuable and supported (any deprecation date).
