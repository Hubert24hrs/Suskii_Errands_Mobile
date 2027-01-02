# Contracts Changelog

All notable changes to the published contracts. Semantic versioning: **MAJOR** for breaking changes (a client built against the previous version stops working), **MINOR** for additive changes, **PATCH** for clarifications and fixture fixes.

Every MAJOR entry must link a migration note in `HANDOFF.md`.

## [Unreleased]

**MINOR**: an errand that is replaced stays once somebody has answered to it (2027-01-02, `20261231211000`).
- **`cancel_request`** with the reason `replaced` answers `ERR_JOB_NOT_CANCELLABLE` for an errand that is neither a draft
  nor only posted, and changes nothing. With every other reason, and with none, it cancels as before. The app and the
  website give this reason for the errand that a corrected one takes the place of, and for both, the released apps too,
  that code means that the old errand stays. No argument and no shape changes.

**MINOR**: the parts of version 1.7 together (2027-01-01, `20261231210100`). No argument and no shape changes, except
for one list more in the copy of somebody's data, which no app reads.
- **`reopen_kyc_step`** answers `ERR_ILLEGAL_TRANSITION` with the detail `suspended` for an ID number whose provider is
  suspended, to everybody but a super admin. Nothing is changed by the call, and the same one goes through once the
  suspension is over. The photo of the ID and every other step can be taken back at any time, as before.
- **`kyc_decided_steps`** also has approvals that are older than 90 days, while their provider is suspended and for 90
  days after that. The newest still come first, so these are at the end. A refusal leaves after 90 days, as before.
- **`meet_tag_along_count`** is null for a member whose plan includes Tag along and whose selfie was approved, also while
  another main photo keeps the tick away. Somebody without the approval or without the plan reads the number.
- **`admin_meet_decide_verification`**: `not_same_person` also ends what the member had agreed in a Tag along, for both,
  as `underage_appearance` does. Both get the notices that exist (`notification.meet.tag_along.left` and
  `.called_off`), and the author's Tag along is open again when it has not begun. What nobody has said yes to waits for
  the next selfie. The other reasons change nothing of it.
- **`admin_meet_resolve_report`** takes the outcome `content_removed` for a report about a Tag along (`subject_kind`
  `meet_tag_along`) with the reason `asking_for_gifts`: the Tag along comes down, or the request loses its words, and
  the report is `actioned`. Every other report about money is ended as before.
- **The copy of somebody's data** has `account.identity_documents`, a list: `id_type`, `issuing_country`, `first_name`,
  `last_name`, `date_of_birth`, the last three null where the form did not ask. The number is not in it.
- A selfie that waits also waits for a case about its owner's age, not only for a report, before it ends as `expired`.
- The name and number of the person at the place go 90 days after an errand that waits for its provider to be paid out
  (`settlement_pending`), as after every other one that is over.

**MINOR**: small points (2027-01-01, `20261231210000`).
- **`set_request_business_details`**: `p_organization_id` may be left out, which means that there is no business. The
  released apps leave an empty value out of a call, so for them an errand can be made a personal one again.
- **`publish_request`** names `ERR_PLACE_OUTSIDE_COUNTRY` in the catalogue. It has answered it since `20261231110000`.

**MINOR**: Tag along in Meet, switched off (2026-12-30, `20261231180000` to `20261231180300`, ADR-0071). While the
flag `meet.tag_along` is off nothing of it shows on any screen of an app in use. New to them are only the flag and the
setting of that name in `get_bootstrap` and the perk `tag_along` in the plans, and they ignore all three. They need to
know none of it once it is on either: they ignore a feature and a perk they do not name.
- **New functions.** `meet_tag_alongs`, `meet_get_tag_along`, `meet_my_tag_alongs`, `meet_create_tag_along`,
  `meet_ask_tag_along`, `meet_respond_tag_along_request`, `meet_withdraw_tag_along_request` and `meet_cancel_tag_along`.
  Every reader gets the same shape, with null for what is not theirs to know: `v1/fixtures/meet/tag-along.json`. With
  the flag off they answer `ERR_FEATURE_UNAVAILABLE`, but calling off, taking back and saying no stay possible.
  `meet_tag_along_count` is for somebody who does not take part yet: how many people here look for company, a number
  up to 100 and nothing else, and null for whoever has the tick and a plan.
- **Answers, not errors.** What may not be written is answered, as in a chat: `meet_create_tag_along` has the `status`
  `posted` or `blocked`, with the `field` and the `reason`, and `meet_ask_tag_along` has `sent` or `blocked`. A yes that
  comes too late is answered with `closed`. After `texts_per_day` texts both answer `ERR_RATE_LIMITED`.
- **Codes.** `ERR_MEET_TAG_ALONG_NOT_FOUND`, `ERR_MEET_TAG_ALONG_CLOSED`, `ERR_MEET_TAG_ALONG_LIMIT` and
  `ERR_MEET_TAG_ALONG_TIME_INVALID`. `ERR_MEET_PERK_REQUIRED` names the perk `tag_along`, and
  `ERR_MEET_PROFILE_INCOMPLETE` has the detail `paused` here.
- **Where it shows.** `meet_get_state` lists the feature `tag_along`, and has `unread.tag_along`, only for whom it is
  on. `remote_config` has the setting `meet.tag_along`, and `meet.tiers` the perk in Premium, so in Gold too, and in
  VIP. An app says nothing about it on the page of the plans before the feature is listed.
- **Around it.** `notification_kind` has `meet_request`, counted with likes and winks in the settings. `meet_report` takes
  the subject `meet_tag_along`, and `admin_meet_moderation_queue` returns it with the content of a Tag along or of a
  request for one. A match can begin with a yes to a request (`state-machines/meet_match.json`, transitions 8 and 9).
- **On the way out.** `meet_unmatch`, `meet_block`, `change_my_country`, `meet_delete_profile` and
  `request_account_deletion` also end what the person had agreed here, and tell whoever was counting on it. Their
  arguments and answers are the same. What two people had agreed and may not keep any more, because of a decision about
  one of them, reads so to both at once, and both are told within five minutes.
- **Changing country, with the flag on or off.** `change_my_country` answers `ERR_RATE_LIMITED` for the fourth real
  change in a day, and the six hours between two Meet areas go on in the next country: `meet_set_area` can answer
  `ERR_MEET_RATE_LIMITED` there. The released apps have words for both.
**MINOR**: ordering at home from abroad, the server's part (2026-12-31, `20261231110000` to `20261231110500`,
ADR-0074). Every function keeps its arguments and its answer, and the released apps go on as before; for the one new
code they show their general error.
- **`publish_request`** refuses an errand whose pickup or drop-off is not in the errand's country: new code
  `ERR_PLACE_OUTSIDE_COUNTRY`, with `pickup` or `destination` as its detail. The errand stays a draft. A scheduled
  errand keeps the code in `schedule_failed_reason`, and its customer gets the notice that exists.
- **`create_request`** takes any pin for a draft, as before. With `p_created_via` = `concierge`, which is Ask Suskii's
  card and posts the errand with the same tap, it answers the same code and detail and writes nothing, so the card can
  send the errand again with another pin.
- **`set_request_business_details`** without an organisation keeps `p_onsite_contact_name` and
  `p_onsite_contact_phone`, each optional, for a personal errand; the other details are dropped. It answers null, as
  before. The number is part of what the idempotency key stands for, so a changed number needs a new key.
- **`request_business_details`**: `organization_id` can be null. A personal errand has a row only when somebody was
  named. The same people read it as before, the provider once the errand is paid for and theirs. 90 days after the
  errand has ended the name and the number are deleted: a personal errand has no row then, a business errand keeps the
  rest of its row.
- **`set_first_country`** is new: `set_initial_country` with an idempotency key and the country the phone is in
  (`p_phone_country`), which is only ever counted. `set_initial_country` stays as it is.
- **`get_bootstrap`**: `remote_config` has `payments.card_first_abroad`, `false`. While it is true, a client whose phone
  is outside the errand's country ticks "Card" first.
- **`analytics_report`** knows `first_countries_monthly`: `day` (the last day of the month, today in a running one),
  `country_code`, `phone_country` (ISO 3166-1, or `other`) and `accounts`, null for a small number.
- The copy of somebody's data has `onsite_contact` with each errand: null, or `name` and `phone`.
- **`db-types/tables.json`** follows `ALTER COLUMN` from now on. That also corrects
  `meet_subscriptions.entitlement`, which has had no default since `20261206150000`.
**MINOR**: well lit and sharp pictures, the server's part (2026-12-31, `20261231100000` to `20261231100300`,
ADR-0073). The apps in use call and read everything as before.
- **`get_bootstrap`**: `remote_config` has `photos.quality`, for every picture a person takes or picks:
  `{"mode": "ask", "sharp_ask": 12, "sharp_hint": 20, "light_ask": 90, "light_hint": 130, "white_hint": 30}`. `mode` is
  `off`, `hint` or `ask`. A country row takes the place of the global one as a whole, and no value is checked when it is
  stored: an app that finds the key, or a part of it, missing or strange uses its own copy of the same numbers.
  `light_ask` asks for nothing yet, it is only counted.
- **`meet_submit_photo`, `meet_post_status`**: a last argument `p_ask_person` (boolean, default false), "please let a
  person look". Such a photo is checked for safety as always and then waits for a person, also where clean photos are
  approved at once. Six a day for photos and photo statuses together (`meet.photos.ask_person_per_day`), then
  `ERR_MEET_DAILY_LIMIT` and nothing is taken. This day begins at midnight UTC for everybody.
  `ERR_INVALID_ARGUMENT` with a text status. Both answer as before.
- **`admin_meet_moderation_queue`**: `context.photo_label` can have `needs_person`: `asked` (its owner asked for a person)
  or `blurred` (the next line), beside `scan`, `found` and `reason` when the check has something to say too.
- **`meet_get_my_profile`**: behind a switch that is off (`meet.photos.quality_checks`, `refuse_blur`), the server sends a
  very blurred profile photo back by itself: `rejected` with `low_quality`. After a profile's first one the next goes
  to a person (`blurred`) and takes one of that day's six; with none left it is sent back too. The notice is the one a
  person's refusal sends, with `reason_code` in its params.
- **`admin_meet_user_summary`**: every entry of `refused_photos` says in `review_source` whose decision it was: `auto`
  (the system, with `decided_by` null), `person`, or null for one from before this was kept. It stays when another
  photo takes the place and `status` turns to `removed`.
- `edge-functions.openapi.yaml`: what `meet-media-worker` measures. No app calls it.
**MINOR**: the blue tick belongs to the photos a selfie was compared with (2026-12-31, `20261230230000`,
`20261230230100`, ADR-0072). `verified` keeps its name and its meaning everywhere, and the released apps read all of
it. The console that sends no photo ids goes on working.
- **The rule.** The tick shows while the member's main photo, the first approved one, is a photo the selfie was compared
  with. It goes when others see another main photo and is back when a compared one is first again.
- **`meet_get_my_profile`**: every photo has `compared`, and there is `verification` with `main_photo_changed` (the tick
  is away because of the main photo) and `in_review` (a selfie waits for its answer). Fixture:
  `fixtures/meet/blue-tick.json`.
- **`admin_meet_decide_verification`** takes a fifth, optional argument `p_photo_ids`: the photos that were really shown
  next to the selfie, the large and the small picture of each (`media_path` and `thumb_path` in the queue). Read with an
  approval only. It answers `ERR_INVALID_ARGUMENT` to an empty list or more than 20, `ERR_MEET_PHOTO_NOT_FOUND` when one
  is not this member's or no photo is left to compare with, and `ERR_ILLEGAL_TRANSITION` when the main photo is not among
  them: show the photos again. Its answer has two more fields: `verified` (the profile shows the tick now) and
  `can_try_again` (Meet lets this member send another selfie).
- **Without `p_photo_ids`** a yes counts for the photos that were in the queue when this person first read it after the
  selfie came in. When the main photo is not one of them, the answer is `approved` with `verified` false and the member
  is asked for a new selfie.
- **Notices** of kind `meet_account`, title `notification.meet.verification.title`, link `/meet/me/verify`: new bodies
  `notification.meet.verification.photo_changed` and `notification.meet.verification.expired`. The one about a refusal
  is sent only to somebody who can try again.
- **A selfie nobody answers** ends as `expired` after `meet.retention.verification_undecided_days` (30) and its picture
  is erased; one whose picture is not there after a day. It counts as no try.
**MINOR**: a provider's ID in one form, and an approval that can be taken back (2026-12-30, `20261230210000` to
`20261230210600`, ADR-0070). No argument and no shape of an older function changes, apart from one more column and more
keys, and the released apps go on sending the number and the photo by themselves.
- **`submit_identity`** is new: the kind, the number and the photo of an ID in one call, both or neither. `p_photo_path` is
  `<user id>/<file>` in `kyc-docs`, uploaded before the call. Leave it out to send a refused number again: the photo that
  waits or is approved stays. `p_issuing_country` (two letters) counts for a passport and a driver's licence and is
  ignored for every other kind. `p_first_name`, `p_last_name` and `p_date_of_birth` are wanted while the flag
  `kyc.id_details` is on; while it is off they are not kept. It answers `document_id`, `id_type`, `issuing_country`,
  `number_status` and `photo_status`.
- **A refused form names the answer.** `ERR_INVALID_ARGUMENT` has `id_type`, `id_number`, `issuing_country`, `first_name`,
  `last_name`, `date_of_birth` or `photo_path` as its detail. `ERR_KYC_STEP_INVALID` says that staff have approved this ID,
  or its number, meanwhile. After ten accepted forms in a day both functions answer `ERR_RATE_LIMITED`.
- **`submit_identity_document`** names the answer in the same way and counts towards the ten. What a number is changes for
  both: the letters A to Z and digits once spaces, dashes, dots and slashes are gone, 11 digits for a Nigerian NIN, no set
  length for a number from Rwanda, 4 to 40 characters for every other one.
- **`get_my_kyc_profile`** has `id_type` at its end: the kind of ID that is on file, on the row `government_id` alone and
  null where there is none. A refused number goes off file, and its kind with it.
- **The country pack** (`country_pack.client` in `get_bootstrap`). `accepted_id_types` is `nin`, `passport`,
  `drivers_licence` in Nigeria and `national_id`, `passport`, `drivers_licence`, `resident_id`, `refugee_id` in Rwanda. A BVN
  or a voter's card is refused now; what is on file under them stays. `id_type_details` is a new, optional key with words
  for a kind, which no pack has yet: [`v1/README.md`](v1/README.md#the-kinds-of-id-in-a-country-pack).
- **For the staff console.** `reopen_kyc_step` takes an approval back and answers `rejected`. `p_reviewed_at` is required and
  names the approval: send the text the server wrote, because a date object cuts its microseconds and then no approval
  matches. `ERR_ILLEGAL_TRANSITION` means that this approval does not stand any more. `kyc_decided_steps` lists the
  decisions of 90 days; for the next page `p_before` is the last row's `reviewed_at`, as the text it came as.
  `get_kyc_step_payload` answers for the photo's step too, and for both steps of an ID with `issuing_country_given`,
  `number_on_another_account`, `first_name`, `last_name`, `date_of_birth`, `number` and `photo` beside the keys it had. An
  account without a country is open only to staff who work for all of them.
- Somebody whose approval is taken back gets the notice of a refusal, `notifKycRejectedTitle` with the link `/verify`, and
  their standing is worked out again: no new work, as after a document that ran out.
**MINOR**: Meet selfies among what waits for staff (2026-12-30, `20261230200000`). The staff console and the
monitoring read this, no app does.
- `admin_overview` has two more columns, at its end: `meet_selfies_waiting` (integer) and
  `meet_selfies_oldest_hours` (integer, whole hours). Both are null for a role that does not decide selfies, and the
  second when none waits.
- `health?scope=queues` has `checks.meet_selfies`, with the hours of the other queues (`ops.queue_alarm_hours`), and
  also fails for it.
- A selfie counts from the moment it was sent until it is decided, while its picture is there and its member is
  neither suspended nor turned away from Meet.
**MINOR**: nobody pays for a provider who may not take work any more, and an alert address belongs to one account
(2026-12-31, `20261230130000`, `20261230130100`, `20261230130500`). No argument and no shape changes, and the released
app reads all of it.
- `get_payment_quote` and `start_payment` answer `ERR_OFFER_NOT_ACTIVE` while the provider whose offer was accepted
  may not take work: suspended, not verified any more, or in a suspended business. Nothing is written. The question
  comes before the promo code, and also when an attempt is already open. `cancel_request` costs nothing then; with an
  attempt open it works once that has ended, as before.
- Money that arrives for such a provider goes back at once. The payment becomes `failed` with `failed_reason_key`
  `provider_unavailable`, the errand `agreed`, and the customer gets `notification.payment.refunded.title` with
  `reason_key` `paid_after_close`, as for every payment that arrives too late.
- `payment_exceptions`: an open `late_capture` whose `detail.reason` is `charge_id_unknown` closes by itself when the
  errand takes the money after all, as it did when the money was refunded.
- `register_device`: an alert address belongs to the last registration that names it, and leaves every other one.

**MINOR**: sign-ups that people left halfway (2026-12-30, `20261230120000`). No argument and no shape changes, and
the released app reads all of it.
- `meet_get_state`: `profile.status` is `draft` for somebody who left the sign-up with a photo and no area. It is
  stored as `pending_review`, and is reported so until six hours after the last photo, to everybody whom others have
  met, and to whoever hosts or goes to a meet-up that is still ahead. From `draft` an app leads back to the sign-up.
- `get_my_kyc_profile` for a provider: `government_id` is `in_progress`, not `in_review`, while the country asks for a
  photo of the ID and none is in review or verified.
- `decide_kyc_step` refuses to approve such a number (`ERR_KYC_INCOMPLETE`). It can still be refused.
- `provider_verification` and `customer_verification` become `in_review` only once every required step is sent, as
  `submit_kyc_for_review` demands. A step refused and sent again while another is missing makes them `pending`.
- `health?scope=queues` leaves such a number out of `id_checks`. With the photo it counts from the later of the two.

**MINOR**: an alarm for payments that are not in the books (2026-12-25, `20261225180000`, ADR-0068).
- `edge-functions.openapi.yaml`: `health?scope=money` has `checks.unbooked_payments` and also fails for it. Only the
  monitoring reads it, no app does.

**MINOR**: version 1.6.1 of the app (2026-12-25), nothing on the server.
- **Errors.** New client-only code `ERR_MICROPHONE_UNAVAILABLE`: the phone gave a call no microphone. The app
  raises it; no function does.
- **Notice settings.** Without a stored row push is on, and SMS, email and marketing are off. The server has always
  sent the first three that way (`private.notification_channels`) and sends no marketing. The app and the website
  read all four as on, and stored them so with the first change to any switch.
- **The provider's list.** The app and the website pass `p_radius_m: 30000` and `p_limit: 50` to `provider_feed`. Its
  defaults, 5 km and 20 rows, are unchanged.

**MINOR**: build 39 of 1.6.0, everything else of 2026-12-22 (`20261222120000` to `20261222150600`). One
function changes what it does for every caller, `invite_member_by_phone`; the apps and the console of the
same round no longer call it. Everything else adds, or refuses something that was never right.
- **Errands.** `open_ticket` takes any subject of 1 to 120 characters in `p_category`
  (`ERR_INVALID_ARGUMENT` otherwise), and `support_tickets.category` holds it. `requests` gains
  `schedule_failed_at` and `schedule_failed_reason`, readable by its customer and written only by the server. A
  published errand's `expires_at` is 24 hours later or its `scheduled_at`, whichever is later, and its customer
  is told when it closes (`notification.request.expired.title`) and when a scheduled one could not go out
  (`notification.request.scheduled_failed.title`). A dispute on a job somebody was sent to by their business
  leaves `provider_received_minor` and `refund_on_job_minor` out for them.
- **Links in notices.** A chat links to `/chat/<request id>` with `request_id` in its params, a counter-offer to a
  provider and an accepted offer to `/offers`, and a missed call, a cancelled job or a settled top-up to a provider
  or worker to `/provider/jobs/<request id>`. `/requests/<request id>` is only ever sent to the errand's customer. A
  worker who is handed a job is told.
- **Money, for the person paid.** `my_wallet_transactions` gains `rejection_reason_key`, and lists a failed job payout
  as `payout:<id>` with status `failed`. `payout_accounts.name_check` can be `staff`; `payouts.gateway` can be `manual`
  (ADR-0066). A payout that waits for the gateway's balance changes nothing for the apps. One the gateway paid after it
  had ended here keeps its amount out of the available balance until staff have booked it.
- **Money, for the console.** New: `staff_manual_payouts`, `staff_manual_payout_totals`, `staff_take_manual_payout`,
  `staff_record_manual_payout`, `staff_unchecked_payout_accounts`, `staff_open_payout_account`,
  `staff_confirm_payout_account`, `staff_release_payout` and `staff_job_contact`; the codes `ERR_PAYOUT_TAKEN`,
  `ERR_PAYOUT_BLOCKED` and `ERR_BANK_REFERENCE_USED`. `approve_withdrawal` and `review_config_change` answer
  `ERR_INVALID_ARGUMENT` when `p_approve` is null, and the person who signed first may refuse. `payment_exceptions.kind`
  can be `payout_held`, `refund_failed` or `payout_paid_after_end`. `staff_unchecked_payout_accounts` says with `currency`
  and `waiting_minor` what the person's finished jobs will be paid once an account is checked: the same sum on each of
  their accounts. `staff_record_manual_payout` answers `failed` to `not_sent` when the account is gone or the job was
  charged back, and `staff_take_manual_payout` answers `ERR_PAYOUT_ACCOUNT_NOT_FOUND` for an account that was removed.
- **The dashboard.** `admin_overview` returns seven more columns: `payouts_by_hand_waiting`, `tickets_waiting`,
  `kyc_waiting`, `withdrawals_waiting`, `exports_waiting`, `reports_waiting`, `meet_reports_waiting` (integer; null when
  the caller cannot work that queue). The first also counts finished jobs whose provider has no checked account.
  `GET /health` takes `scope=queues`, and `scope=money` has `payouts_paid_after_end` and, under `payouts_by_hand`,
  `account_unchecked`.
- **ID checks.** `kyc_review_queue` returns the ID photo's files on the `government_id` row.
  `submit_identity_document` refuses a Nigerian NIN or BVN that is not eleven digits.
- **Businesses.** New: `invite_member_by_email`. `invite_member_by_phone` answers `ERR_FEATURE_UNAVAILABLE` to
  everybody. `my_organization_members`, `my_organization_invitations`, `accept_organization_invite` and `remove_member`
  cover invitations by email: until one is accepted the list shows an opaque id and the masked address.
- **A closed country.** `get_bootstrap` answers an account's own country pack while that country is closed, with
  `country_pack.status` `disabled`. It answered null, and neither app could start. For a visitor, or an account without a
  country, a closed country's pack is null as before.
- **Addresses.** `/geocode` also takes `{address, country_code, language}` and answers `{label, lat, lng}`, all null when
  nothing was found.
- **Referral codes.** The switch `referrals` is on in every country; no reward is paid. `ERR_REFERRAL_TOO_LATE` and
  `ERR_REFERRAL_ALREADY_ATTRIBUTED` have clearer descriptions.
- **Reports and staff decisions.** New: `report_meetup`, `user_report_queue`, `resolve_user_report`,
  `moderation_case_detail`, `admin_meet_take_report` and `ERR_REPORT_NOT_FOUND`. `report_user` takes the fixed reasons and
  at most 2,000 characters of details, `ERR_INVALID_ARGUMENT` otherwise. `resolve_user_report` has the outcome `escalated`;
  every outcome but `reviewing`, and `decide_moderation_case`, answer `ERR_REAUTH_REQUIRED` without a recent code. The queues
  and details carry `taken_by`, `taken_by_first_name` and `taken_at`, and `user_report_queue` also `escalated_at` and
  `held_subject`. Reason `underage` or `child_safety`, sent about the other side of an errand the two have together, puts
  that person's Meet profile on hold until the report is closed. Neither of them is told.
  `meet_reports.subject_kind` can be `meetup`. A member reads nine columns of their own errand reports and no meet-up report.
- **Suskii Meet.** `meet_report` with subject `none` and reason `child_safety` is taken from everybody Meet is open to, with
  or without a Meet account of their own. New: `meet_ended_chats`, the chats a member can no longer open, each with the other
  one's last message, which `meet_report('meet_message', ...)` takes until the 30-day purge. `meet_check_in` answers `refused` to a retry within 30 days, and `meet_get_state` answers `none` after them
  (ADR-0064). `list_meetups` can answer `ERR_MEET_UNAVAILABLE`. `meet_get_state().unread.requests` counts message requests. A
  cancelled meet-up that staff took down has no description and no host name. `pending_review` can be returned for a photo in
  countries where photos are approved automatically (ADR-0065); `gateway_meet_media_ingested`, service role only, takes a
  ninth, optional argument `p_scan`. A bio or an answer that says its author is a child stays with staff after it is edited
  or deleted, and its author is on hold until they have decided.
- **Client codes**, never raised by the server: `ERR_SAME_PASSWORD` (Supabase Auth's `same_password`),
  `ERR_SECOND_FACTOR_REQUIRED` (`insufficient_aal`), and `ERR_EMAIL_NOT_SENT`, which a client recognises by the words
  "Error sending ... email" because Supabase Auth gives a refused email no code.

**MINOR**: calls, notification switches, a provider's own offers, the customer's map and the age
question for meet-ups (2026-12-22, `20261222150000`). Two functions added; nothing removed.
- **`my_offer_requests()` returns a set**, new, signed-in callers: one row for each of the caller's
  own offer threads, newest first, at most 200: `thread_id`, `request_id`, `category_key`,
  `is_custom_category`, `custom_category_label`, `description`, `urgency`, `pickup_approx_lat`,
  `pickup_approx_lng` (rounded as in `provider_feed`), `has_destination`, `scheduled_at`,
  `item_float_minor`, `currency`, `request_status`. The label and the description are NULL once staff
  have taken the errand's words down, and an errand of somebody the caller blocked, or who blocked
  them, has no row. Once the errand has left the feed for a provider who is not the caller, everything
  that can be NULL is, `has_destination` is false and `request_status` is `closed`. Ask Suskii cannot
  call it: it is not on the AI tools' allow list.
- **`job_live_position(p_request_id uuid)` returns a set**, new, signed-in callers on the job: `lat`,
  `lng` and `seconds_ago` of the place the person doing the job was last seen since they set off, at
  most one row, and only while the errand is `en_route`, `arrived` or `in_progress`.
  `ERR_JOB_NOT_FOUND` for everybody else. The live positions still come over the job's channel; this is
  what the map starts with, and what it asks again when the channel is quiet. `get_shared_trip` answers
  the same place. Not on the AI tools' allow list.
- **`heartbeat`**, same signature: it files a position on a job only once the job has begun, and only
  for the person doing it, not for the business that sent them.
- **`notification_preferences`**: UPDATE now covers `user_id`, `channel` and `category` as well as
  `enabled`, `quiet_start` and `quiet_end`, so the row can be saved as an upsert, which is how both
  apps save it. A row still belongs to the caller before and after.
- **`create_meetup` and `join_meetup`** can raise `ERR_MEET_ELIGIBILITY_REQUIRED`, an existing code:
  Meet is open for the account and it has not given a date of birth, or was refused as a minor more
  than 30 days ago. Ask for the date with `meet_check_in` and try again. Looking at meet-ups does
  not ask.
- **`start_call`**, same signature: a call is given up after 60 seconds instead of 45, its push
  leaves at once and carries `alert: "job"`, so it rings on the `job_alerts` channel (ADR-0067). It
  raises `ERR_BLOCKED` after a block either way, as sending a message does.
- **An accepted counter-offer** tells the customer who wrote it (`offer_accepted`, with
  `/requests/{id}`). It told the provider who had just accepted it.

**MINOR**: OD-79, answered by the owner on 2026-12-21 (`20261221120000`). Every account gives a
phone number that Suskii's safety desk and support reach it on; signing in does not change, and
there is still no phone sign-in. Two functions added and one column; the catalogue goes from 298
functions to 300. Additive except for one staff read that narrows: `admin_onboardings_list` masks
`phone` now, and the admin console only displays it. `get_bootstrap` gains a field, and an older
build that never reads it keeps working, which is why a client treats a missing
`has_contact_phone` as `true`.
- **`set_contact_phone(p_phone text, p_idempotency_key text)` returns `jsonb`**, new, signed-in
  callers: `{"masked": text, "verified": boolean, "set_at": timestamptz}`. Takes E.164, or a
  national number with its one trunk 0, completed with the calling code of the caller's profile
  country (`0803 123 4567` in Nigeria is `+2348031234567`); spaces, brackets and dashes are
  ignored. Anything else is `ERR_INVALID_ARGUMENT`, including a national number from an account
  with no country. Keyed: the same key and the same number replay the first answer, a different
  number under the same key is `ERR_IDEMPOTENCY_KEY_REUSED`. One number per account: a second
  call replaces the first. Ten saves a day per person unless `limits.contact_phone_per_day` in
  remote config says otherwise; past that, `ERR_RATE_LIMITED`. A replay is not a save, and a
  refused number is not counted. `verified` is false until a texted code confirms the number, and
  nothing sends one yet, so every number on file is unconfirmed, including the sign-in numbers the
  migration copied over; giving the same number again keeps a confirmation, a different number
  starts unconfirmed. Two accounts may give the same number. The number is sealed in the database
  and never comes back to a client in full. On the AI tools' deny list.
- **`my_contact_phone()` returns `jsonb`**, new, signed-in callers: the caller's own number in the
  same shape, masked, or NULL when there is none. On the AI tools' deny list.
- **`get_bootstrap`**: the `user` object gains `has_contact_phone` (boolean), false while the
  account has no number on file. The apps ask for one while it is false.
- **`profiles.contact_phone_set_at`** (timestamptz, nullable), new: when the number was last
  given, NULL while there is none. Readable on your own row with the rest of the profile; no
  client may write it.
- **`sos_contact_phone`**, same signature: the number the person gave, and only for an account
  that has never given one, the number it signed in with before phone sign-in was removed. NULL
  when there is neither.
- **`admin_user_search`**, same signature: a whole number, with its `+` or as 10 to 15 digits,
  finds the account whose contact number it is. The last digits alone still match only the number
  an account signed in with.
- **`admin_onboardings_list`**, same columns: `phone` is now masked (`+234••••••4567`), the contact
  number's mask or, for an account without one, the mask of the number it signed in with. It was
  the raw sign-in number.
- **Unchanged on purpose**: business invitations (`invite_member_by_phone`,
  `my_organization_invitations`) still match the number an account signed in with, and
  `my_organization_members` still shows an invited member as the mask of the number the owner
  typed.

**MINOR, breaking narrowly**: the owner, 2026-12-21 (`20261221110000`, ADR-0063), and the review
of the same day. No signature, column, enum or error code changes; in the catalogue only
`defined_in` moves, for `submit_kyc_step` and `decide_kyc_step`. Not MAJOR because no shipped client
stops working: no version of the app or the website, from M9.8 on, has sent a kind that
`submit_kyc_step` now refuses through it. The ID number and the police clearance go through their
own functions, and the others are not sent at all. Whether to call it MAJOR instead is the owner's
decision.
- **A provider's default steps** are `government_id` and `id_document_capture`, with no
  `police_clearance`. A `remote_config` `kyc_steps_provider` row still wins, for every country or
  for one. `get_my_kyc_profile('provider')` and `submit_kyc_for_review` follow the list, so a
  client that draws the steps from `get_my_kyc_profile` needs no change.
- **Rwanda's `accepted_id_types`** (`countries.config.client`, which `get_bootstrap` returns as
  `country_pack.client`) gains `drivers_licence` at the end: `national_id`, `passport`,
  `drivers_licence`.
  `submit_identity_document` accepts it there under that name.
- **Provider standing**: a `provider_verification` of `pending`, `in_review`, `rejected` or
  `expired` becomes `verified`, once, where every step the new list asks for is verified and, for
  the ID number, the number is on file. No standing goes down.
- **`submit_kyc_step`** takes only `id_document_capture`, `vehicle_documents`, `credentials`,
  `address` and `guarantor`. Any other kind raises `ERR_INVALID_ARGUMENT` (22023) before anything
  is recorded, with a DETAIL naming the function to use for the two that have one: `government_id`
  goes through `submit_identity_document` and `police_clearance` through `submit_police_clearance`.
  The face checks are the vendor's verdict (`start_verification_session`), and `payout_account`
  waits on the gateway. Before this, a verified provider could reopen and swap their approved
  number, an applicant could be approved with no number on file, and a police clearance could skip
  its consent. The breaking part: a direct caller that sent `government_id` with a photo, as the
  admin console's end-to-end seed did, sends `id_document_capture` instead.
- **`decide_kyc_step`** refuses to approve a `government_id` step with no number on file, or a
  `police_clearance` step with no certificate waiting for the decision: `ERR_KYC_STEP_INVALID`,
  already in its list, with a DETAIL. Rejecting either still works, which asks the person to send
  it again. Only a step sent through `submit_kyc_step` before this change can be in that state.
- `submit_police_clearance` still raises `ERR_CONSENT_REQUIRED` without the `criminal_record_check`
  consent, which no client records yet, so a country that configures the police step needs the
  clients to record it first.

**MINOR, breaking narrowly**: audit 2026-12-20, R.10 to R.12 and the review of the same day, with
the owner's decisions D1 to D3 (`20261220170000`). One function added, one read narrowed, and the
SOS realtime events moved; the catalogue goes from 297 functions to 298. Migration note in
`HANDOFF.md`, 2026-12-20, *the SOS screens and the safety desk say what works*. Not MAJOR because
no shipped client stops working: no signature changes, the read that narrows was used by no
shipped screen (the screens that watch an alert are the customer's own), and an SOS sheet that
listened on `job:{id}` still refreshes on its 15-second read. Whether to call it MAJOR instead is
the owner's decision.
- **`sos_contact_phone(p_incident_id uuid)` returns `text`**, new, for staff (D2): the phone
  number on the account of the person who raised the alert, in E.164, or NULL when the account
  has none, as an account its owner made with email or Google does not. Super admins, and support
  agents and country admins whose countries include that person's, signed in with a second factor;
  anyone else gets `ERR_PERMISSION_DENIED`, and so does a member of staff who raised the alert or
  is on its errand (D1, the rule disputes keep). `ERR_INVALID_ARGUMENT` for a NULL id,
  `ERR_SOS_NOT_FOUND`, and `ERR_ILLEGAL_TRANSITION` once the alert is closed. Every call that
  passes those checks writes `sos.contact_phone_read` to the audit log before the number is read;
  a refused call writes nothing. No idempotency key: it writes nothing but the log. On the AI
  tools' deny list.
- **`sos_incidents`**, read (D1): the person who raised the alert, and staff (super admins in
  every country, support agents and country admins in theirs) who are not on its errand. The
  participant clause is gone, so the other person on the errand reads no row and cannot learn that
  one exists. That holds for the row when they also work for Suskii; the desk's `ops:sos` still
  delivers the alert's id to them (audit 2026-12-20, S2.1, open). Columns unchanged.
- **Realtime** (D1, D3): `job:{id}` no longer carries `sos.raised`. `user:{id}` carries
  `sos.raised` `{incident_id, request_id, status}` and `sos.updated`
  `{incident_id, request_id, status}` for an alert that user raised. `ops:sos` admits support
  agents and country admins as well as super admins, and its `sos.raised` and `sos.updated` are
  `{incident_id}` alone, like `sos.escalated`: `sos.raised` no longer names the errand, the city or
  the country, and `sos.updated` no longer carries the status, because a topic cannot be limited to
  a country or kept from a desk member on the errand. Re-read the alert through `sos_incidents`. No client may send on an `ops:` topic any more (`realtime_send_own_topics`);
  none did. `channels.json` is now generated from each function's live definition, so it lists
  `sos.raised` and `sos.updated` under `user:{id}` and nothing about SOS under `job:{id}`. It also
  drops `notification` from `user:{id}`: nothing has sent it since `20260921120600` replaced
  `private.notify`, and no client listened for it.
- **`update_sos_incident`** refuses (`ERR_PERMISSION_DENIED`) a member of staff who raised the
  alert or is on its errand.
- **`raise_sos`** no longer writes `sos_incidents.trusted_contacts_notified` or
  `partner_notified_at`. Nothing sends to a trusted contact or to a partner, so both keep their
  defaults, 0 and NULL, until something that does send writes them. A client must not show either
  as proof that somebody was told. `partner_id` is unchanged. Breaking only for a client that
  showed the count, which is the fix. Rows written before this change keep their old values.
- **`update_sos_incident`**, same signature: no longer writes `partner_ack_at`; a note is added
  after the earlier notes instead of replacing them, and the person who raised the alert can read
  them all; each call writes `sos.update_incident` to the audit log (the statuses, and whether a
  note came) and sends `sos.updated` to the raiser's `user:` topic.
- **`ERR_ILLEGAL_TRANSITION`** now describes records other than jobs and offers too: a closed SOS
  alert takes no further change, and `sos_contact_phone` gives no number for it.
- **`get_bootstrap`**: Nigeria's `country_pack.client.emergency_numbers` lists 112, and
  `feature_flags` carries `trip_share`, `false`. A client offers "Share live trip" only when it is
  `true`: `create_trip_share` returns no `url` until a public page exists for the link to open, and
  it does not read the switch, so an older client can still create a row. The app follows from the
  first build made after this change merges (build 36, 1.6.0, was made before it and still shows
  the button); the customer website follows with its own change, `fix/web-copy-matches-product`.

**MINOR, breaking narrowly**: audit 2026-12-20, R.15 (`20261220160000`, ADR-0062). The catalogue
changes `defined_in` for two functions and lists one more error code for one of them.
- **`submit_identity_document`**: `p_id_type` must be a kind the caller's country accepts
  (`countries.config.client.accepted_id_types`). Spellings are matched and the pack's own name is
  stored; anything else raises `ERR_INVALID_ARGUMENT`. Sending a different number once one is
  approved raises `ERR_KYC_STEP_INVALID` (new for this function). A submission queues the
  `government_id` step as `in_review`.
- **`get_kyc_step_payload`** returns the kind and number of a `government_id` step to a
  verification officer, behind the same gates as the other typed steps.
- **A provider's default steps** are `government_id`, `id_document_capture` and
  `police_clearance`. `provider_facial` returns only through `remote_config` `kyc_steps_provider`.
- Breaking only for a client that sends a kind its country does not accept. The app and the
  website now offer the pack's kinds.

**MINOR, breaking narrowly**: audit 2026-12-20 (`20261220140000`). No signature or column
changes. One new error code, `ERR_ORGANIZATION_COUNTRY_MISMATCH`; otherwise the catalogue's only
difference is `defined_in` for the three functions.
- **`change_my_country`** also raises `ERR_COUNTRY_CHANGE_BLOCKED` for an active member of a
  business moving anywhere but the business's own country (audit 2026-12-14 B.3; owner
  2026-12-15). A move into the business's country is allowed, which also brings back a member
  already elsewhere. An invitation not yet accepted and a membership that has ended hold nobody.
  Breaking only for a business member who could switch before, which is the fix.
- **`accept_organization_invite`** raises `ERR_ORGANIZATION_COUNTRY_MISMATCH` when the business
  is in another country than the caller's profile: nobody joins a business from elsewhere, or
  switches country between the invitation and accepting it. They switch to the business's country
  first, and the invitation stays. A business that has not invited the caller still answers
  `ERR_ORG_NOT_FOUND`. A client without a message for the new code shows its generic error.
- **`provider_feed`** also returns an open request the caller was told about
  (`private.request_fanouts`), however far, so the feed shows what the job alert rang for. Every
  other rule of the feed still applies, and `distance_m` is the real distance.
- **`get_bootstrap`**: `remote_config.voice_languages` is `false` for every language, and
  `feature_flags` carries `promos` and `referrals`, both `false`. A client treats a switch it is
  not sent as off.

**PATCH, documentation**: audit 2026-12-19b, A.17. `README.md` item 10 says how a `geography`
column reaches a client. It is hex EWKB through PostgREST, because PostGIS gives `geography` no
JSON cast; GeoJSON is sent only where an RPC builds it. The wire did not change. Every client
decoder had assumed GeoJSON, and now reads both.

**MINOR, breaking narrowly**: audit 2026-12-19b, A.13 (`20261220120000`). Inputs checked more
strictly, as in the 2026-12-18 pass; the catalogue lists one more code for one function.
- **`send_message`**: an `image` or a `voice_note` must name a file in `chat-media` whose first
  folder is `p_request_id`, the folder that bucket's policies read (`ERR_INVALID_ARGUMENT`), and
  the file must exist (`ERR_UPLOAD_NOT_FOUND`, new for this function). Any other kind that
  carries `p_media_path` is refused with `ERR_INVALID_ARGUMENT` instead of being stored.
- Breaking only for the app as released, on whichever backend this migration reaches: its photo
  button sent the fixed path `mock://media/photo.jpg`, so those photos are refused, which is the
  fix. Its location button's fixed point still passes. The app on this change uploads to
  `chat-media/<request id>/` first, sends that path, and shares the device's own location or
  nothing.

**PATCH**: audit 2026-12-19b, A.6 to A.9 (`20261219220000`). Stacked on the two entries below. No
client-facing change, and no generated file changes: every function here is `service_role` only.
- `gateway_refund_begin` raises `ERR_CHARGEBACK_NEEDS_REVIEW` while a chargeback on the refund's
  payment (or, a tip aside, on its job) waits for finance as an open `chargeback_needs_review`,
  and once a chargeback is booked on the payment. Nothing is recorded, so the refund can still go
  once finance resolves the review. `payments-worker` then stops the event instead of retrying it.
- `gateway_confirm_payment` raises `ERR_CHARGEBACK_NEEDS_REVIEW` for a payment with a chargeback
  recorded, as `capture_payment` already declined to fund one. It is `plpgsql` now, not `sql`.
- `payment_exceptions`: a later report with a different `reason` replaces `detail`, keeps the
  old one as `previous_reason` (and a changed amount as `previous_amount_minor`), and reopens a
  resolved row with `reopened_at` and `previous_resolution`. A report that only repeats, names no
  reason, or changes only the payment's `status` leaves the row alone. A `refund_outcome_unknown`
  reported again after it was resolved reopens whatever it says.
- The `why` finance reads on a `chargeback_needs_review` for a payment that is not `held` says
  whether it funded the job: "this payment funded the job and is now <status>", or, as before,
  "this payment did not fund the job".

**MINOR**: audit 2026-12-19b, S.2 (`20261219210000`). Stacked on the entry below, so it merges after
it. No client-facing change.
- `get_security_alarm()` (service_role only, read by `health?scope=security`) gains a
  `webhook_secret` check: `{status, refused_since_accepted, window_hours, fail_at}`. For each
  gateway it counts the webhooks refused since that gateway last accepted one, over the last 24
  hours. It fails at `ops.security_webhook_secret_refusals` (server-only remote config, default 3)
  and warns at half; 0 switches it off. The alarm's top-level shape is unchanged.

**PATCH**: audit 2026-12-19b (`20261219200000`).
- `approve_withdrawal` refuses with `ERR_INSUFFICIENT_BALANCE`, detail "part of this balance is
  held while finance reviews a chargeback", while a chargeback review on one of the provider's
  jobs is open and what it holds leaves the balance short of the withdrawal. That happens when the
  review opened after the request. With no review open, approving is unchanged, and so is
  rejecting. The code is not new; the catalogue now lists it for this function.
- `jobs.settled_at` is now written when a request becomes `settled`, and backfilled for jobs
  settled before. The column was always in the table and was always empty.
- Signatures and return types unchanged; regenerated `errors` and `defined_in` for
  `approve_withdrawal`.

**PATCH**: owner decisions 2026-12-19 (`20261219190000`, ADR-0060, OD-77 and OD-78).
- `resolve_dispute` refuses the staff member who opened the review with `ERR_PERMISSION_DENIED`,
  detail "you opened this review: another officer decides it". Another dispute officer or a super
  admin decides it; the opener can still `withdraw_dispute`.
- `available_balance('provider_earnings', …)` leaves out the share of a job whose chargeback
  finance is reviewing, and never returns less than zero. `request_withdrawal` refuses an amount
  that reaches into it with `ERR_INSUFFICIENT_BALANCE`, as for any amount above the balance.
- Signatures, return types and error codes unchanged; regenerated `defined_in` for
  `available_balance` and `resolve_dispute`.

**PATCH**: audit 2026-12-19 (`20261219170000`). While a chargeback on a job waits for finance as a
`chargeback_needs_review` row, `resolve_dispute` refuses with `ERR_CHARGEBACK_NEEDS_REVIEW` and
`cancel_job` refuses either party with `ERR_JOB_NOT_CANCELLABLE` (detail: the payment is under
review). Both work again once finance resolves the row; the settled-job payout sweep waits the same
way. The service-role `gateway_record_chargeback` now sends a chargeback on a payment that is not
`held` to finance instead of booking it. The service-role `gateway_capture_payment` answers
`exception:late_capture` for a payment with a chargeback recorded, instead of refunding it or
funding the job with it. Signatures unchanged; regenerated `defined_in` for `cancel_job` and
`resolve_dispute`.

**MINOR**: job alerts (2026-12-19, `20261219160000`, ADR-0059). Additive:
- A `request_matched` push carries `alert: "job"` in its FCM data when the server decided it
  should ring: every provider the job reaches, online or offline, and never when quiet hours or the
  provider's own setting took push away. It arrives at FCM high priority on the Android channel
  `job_alerts`, with the sound `job_alert` (`res/raw`), `PRIORITY_MAX` and a 0.6 s vibration three
  times. The visible text is unchanged and generic (SH-17).
- Read the mark, not the kind: a push without `alert` is ordinary whatever its kind, and every
  other push is byte-identical to before.
- The app creates `job_alerts` at start and shows a job alert itself while it is open. Android
  fixes a channel once it exists, so a new sound or pattern needs a new channel id. Until the
  channel exists, a job alert arrives on FCM's fallback channel with the default sound.

**MINOR**: dispute evidence and resolution (2026-12-19, `20261219150000`–`20261219150400`,
ADR-0058). Additive:
- Storage: private bucket `dispute-evidence`, JPEG, PNG or WebP up to 10 MiB, object name
  `<dispute_id>/<uid>/<client_uuid>.<ext>`. A party uploads only into their own folder, while the
  dispute is open or under review and their evidence window is open, while their side has filed
  fewer than `dispute.evidence_max_files` (10) photos and they hold fewer than twice that many
  objects there (uploads never filed count only toward the second). A party reads only their own
  folder; a dispute officer
  in scope who was not on the job reads both. No client update or delete. Clients strip EXIF before
  upload.
- `disputes` gains `customer_evidence_due_at`, `provider_evidence_due_at`,
  `customer_reminded_at`, `provider_reminded_at` and `evidence_purged_at`. Each side has
  `dispute.evidence_hours` (48) from the opening. `jobs` gains `dispute_adjustment_minor`.
- Evidence rows (`dispute_evidence`) are read by the party who filed them and by dispute officers
  in scope who were not on the job; support agents no longer read them.
- New tables `dispute_info_requests` (read by the party asked and by officers) and
  `dispute_notes` (officers only).
- `my_disputes(p_limit)` and `get_my_dispute(p_dispute_id)` for the parties: summaries with
  `my_role`, `opened_by_me`, `opened_by_staff` (support opened it, not either side),
  `evidence_purged_at` (when retention erased the evidence, else
  NULL) and `outcome`; the detail adds `evidence_due_at`,
  `can_submit_evidence`, `can_withdraw`, `photo_slots_left`, `my_evidence`,
  `other_side_evidence_count` and `info_requests`. `outcome` carries `resolution_key`,
  `party_reason`, `fault`, `resolved_at` and `refund_on_job_minor`, plus
  `service_charge_returned_minor` and `customer_returned_minor` for the customer only and
  `provider_received_minor` for the provider only. The other side's evidence is never returned.
- Officer functions (super admin or dispute officer in scope, not on the job, each read audited):
  `dispute_case_facts`, `dispute_evidence_list` (with the bucket to sign each file from),
  `dispute_party_history` (counts only; `disputes_against` counts disputes the other side opened,
  `disputes_opened_by_staff` those support opened) and `request_dispute_info(p_idempotency_key,
  p_dispute_id, p_party, p_message)`, which reopens that side's window for
  `dispute.info_request_hours` (24) and returns the request id.
- `resolve_dispute` gains `p_party_reason text DEFAULT NULL`. `p_note` is still required and is
  now the officer's own note, kept in `dispute_notes`; `disputes.resolution_note` is the reason
  the parties read, NULL when none was given (the apps then show a stock sentence for the
  decision). Notes written before this release were moved to `dispute_notes` and NULLed, because
  `disputes` is readable by both parties and those notes were written for staff.
- `submit_dispute_evidence`: signature unchanged. A party's photo or receipt must be an uploaded
  object in their own folder of `dispute-evidence`; new errors `ERR_EVIDENCE_WINDOW_CLOSED`,
  `ERR_EVIDENCE_LIMIT_REACHED` and `ERR_EVIDENCE_NOT_UPLOADED`. Idempotency key
  `dispute.evidence:<dispute_id>:<client_uuid>`; filing the same file twice returns the same id.
  No shipped client files a party photo, so the narrower path rule breaks nothing in use.
- A partial or full refund decided on a dispute now corrects the job row: `commission_minor` and
  `net_minor` are what the ledger posted, `dispute_adjustment_minor` what came off the price.
  `get_job_earnings` gains `dispute_adjustment_minor`. `my_pending_balance` no longer counts a
  job whose dispute decision already posted the provider's share, which is available instead.
- Notification keys, all deep-linking to `/disputes/<id>`: `notification.dispute.evidence_added.*`
  (no content), `notification.dispute.info_requested.*`,
  `notification.dispute.evidence_reminder.*`. Staff get `notification.dispute.evidence_added_staff.*`.
- `edge-functions.openapi.yaml`: `health?scope=money` also fails while a dispute is
  `ops.overdue_dispute_hours` (1) past the later of its SLA and either evidence window, as
  `checks.overdue_disputes`.
- Evidence is erased `dispute.evidence_retention_days` (180, OD-76) after the dispute ends.
- `fixtures/disputed-job.json` (PATCH): the customer's photo lives in their own folder of
  `dispute-evidence`, both evidence windows are shown, and the provider's note is `note`; it said
  `body`, which no column is called.
No existing argument was renamed or removed.

**MINOR**: stuck payouts (2026-12-19, `20261219130000`, ADR-0057). Additive:
- Two console functions for `finance_officer` and `super_admin`, each needing a step-up staff
  session and acting only inside the caller's countries (the beneficiary's):
  `staff_stuck_payouts(p_limit)` returns `payout_id`, `status`, `currency`, `amount_minor`,
  `country_code`, `gateway`, `gateway_reference`, `gateway_transfer_id`, `stuck_since`,
  `hours_stuck` and `last_checked_at`, longest-stuck first; `staff_check_stuck_payout(
  p_idempotency_key, p_payout_id, p_note)` returns when the check was recorded. Neither changes a
  payout or posts anything.
- `error-codes/codes.json`: `ERR_PAYOUT_NOT_FOUND` can now reach an app (the console), so its
  `surface` is `client` and its HTTP status 400. It also covers a payout outside the caller's
  countries.
- `edge-functions.openapi.yaml`: `health?scope=money` also fails while a payout has waited
  `ops.stuck_payout_hours` (24) on the gateway; the body carries `checks.stuck_payouts` beside
  `checks.stalled_paid_jobs`.
No signature of an existing function changed.

**MINOR**: stalled paid jobs (2026-12-19, `20261219120000`, ADR-0056). Additive:
- `state-machines/job.json` transition 35: staff (`support_agent`, `dispute_officer`,
  `super_admin`) move a stalled paid job from `paid_held` through `in_progress` to `disputed`
  with `staff_open_dispute`. The dispute has `reason_code = 'stalled_job'` and the staff member
  as `opened_by`. New timer `stalled_paid_job` (48 hours, `ops.stalled_job_hours`).
- Three console functions, each needing a step-up staff session and acting only inside the
  caller's countries: `staff_stalled_jobs(p_limit)`, `staff_check_stalled_job(p_idempotency_key,
  p_request_id, p_note)` returning when the check was recorded, and
  `staff_open_dispute(p_idempotency_key, p_request_id, p_note)` returning the dispute id.
- `notification.dispute.opened.*` carries `params.by_staff = true` (with
  `reason_key = 'stalled_job'`) when staff opened the review.
- `withdraw_dispute` can raise `ERR_PERMISSION_DENIED`, only for staff withdrawing a review they
  opened without a step-up session. Unchanged for customers and providers.
- `edge-functions.openapi.yaml`: `health` takes `scope=money` (monitoring key only).
No signature of an existing function changed.
**MINOR**: chargebacks and the money sweeps (2026-12-18, `20261218200000`, ADR-0055). Additive:
- `state-machines/job.json` transition 34: a chargeback while the money is held moves a job from
  any working state, `disputed` included, to `refunded` (system, reason `charged_back`); a job
  with goods money is not moved, because its chargeback is recorded for a person. An open
  dispute on it becomes `resolved` with `resolution_key = 'charged_back'` and no `refund_minor`.
  The provider (and a business's worker) gets `notification.job.cancelled.title` /
  `.body` with `params.reason = 'payment_reversed'`, `by_provider = false` and no amount.
- `payment_exceptions.kind` gains `chargeback_contest`, `chargeback_needs_review`,
  `earnings_recognise_failed` and `float_release_failed`. For the last two, `reference` is the
  request id.
- `gateway_record_chargeback` (service role only) returns NULL instead of raising when the
  chargeback needs a person. While that `chargeback_needs_review` row is open on a job's payment
  (not a tip), the job's goods money is not released and its earnings are not recognised by the
  hourly runs.
No signature changes. Clients that show a job's status already handle `refunded`.

**MINOR**: the owner's rules of 2026-12-18 (`20261218190000`, ADR-0054). Additive only: no return
shape or error code changes, and every existing call still works. `resolve_dispute` and
`dispute_resolution_quote` take an optional `p_fault` (`customer`, `provider`, `platform` or
`none`; anything else is `ERR_INVALID_ARGUMENT`), and `disputes.fault` records it for both parties
to read. With a finding, the whole charge comes back for `provider` or `platform` and none of it
for `customer` or `none`, whatever happens to the price; send the same finding to the quote and to
the decision. Without one, any of the price back returns the whole charge and nothing back keeps
it. A decision that returns the charge alone leaves the payment `partially_refunded`.
`state-machines/job.json` transitions 28 and 29 state the rule. `cancel_job` keeps the whole 5% service charge when the customer
cancels and returns all of it when the provider cancels; a customer at `completed_by_provider` is
refused with `ERR_JOB_NOT_CANCELLABLE` (detail: open a dispute instead), which is what
`state-machines/job.json` transition 24 already said. Transition 25 now lists
`completed_by_provider`, where a provider could always cancel. `countries.referral_rate_bps` is 0
everywhere, so referral screens show nothing earned.
No app calls `cancel_job` yet; when one does, show that the charge is kept before the customer
confirms.

**PATCH**: Edge Function hardening (2026-12-18, `edge-functions.openapi.yaml`). Request bodies have a
ceiling: 16 KiB for an app's or the website's JSON, 32 KiB for `device-integrity`, 64 KiB for
`payments-webhook` and `revenuecat-webhook`; past it the answer is `413 ERR_INVALID_ARGUMENT`.
`payments-client`'s `institutions` is cached per country and limited per person (`429
ERR_RATE_LIMITED`), and a database refusal there keeps its own `ERR_` code instead of a generic
failure. `device-integrity` answers `{passed}` only; the reasons stay on the server. Every browser
response exposes `x-request-id`, including a 500. `payments-webhook` refuses a bad signature with
401 and stores nothing for it, and stores a verified event minimised (ADR-0053). No app or website
reads any field that changed, so no client change is needed.
**MINOR**: Ask Suskii hardening, security pass 2026-12-18 (`20261218170000`; branch stacked on
the settlement change below, #207). Additive for every client built against v1:
- `concierge_start` and `concierge_begin_turn` refuse an anonymous session with
  `ERR_UNAUTHENTICATED` (401 from the `concierge` Edge Function). Anonymous sign-ins are off, so
  no client meets it today. Signatures unchanged.
- The allowance counts the last 24 hours and the last 30 days instead of the person's own day and
  month, so `reset_at`, `day_resets_at` and `month_resets_at` are when a counted message leaves its
  window. An account in its first 24 hours has a smaller daily allowance, remote config
  `ai.quota.new_account` (global default `{"daily": 5, "hours": 24}`, not client-visible); a
  limit staff set for the person wins. Same `limited` values, same `usage` keys.
- A request's landmark notes are moderated when it is published, as its description is. A match
  there holds the request for a person (it still publishes) and never refuses it; the case's
  labels carry `"field": "landmark_note"`. `publish_request` raises nothing new.
- `edge-functions.openapi.yaml`, `/concierge`: `client_actions` gains `maximum: 3`, and
  `proposed_action` documents `open_page:<key>`, which `client_actions: 3` has been able to
  receive since the help cards shipped. The concierge's replies and the errand fields it fills in
  now lose links written without a scheme as well.

**MINOR, breaking narrowly**: security pass 2026-12-18, data (`20261218150000`–`20261218150800`).
Two functions added; one table and some columns no longer readable by clients; inputs checked
more strictly. MINOR rather than MAJOR for the same reason as 1.1.0: no shipped client reads what
was removed (`apps/`, `packages/`, `services/` and `supabase/functions` checked), and every client
selects explicit columns. Catalogue goes from 286 functions to 288.

### Breaking, narrowly
- **`promo_codes` is not readable by clients.** A customer checks a code with `preview_promo`, staff
  list codes with `admin_promo_codes`.
- **Column grants without sealed values**: `organizations` (no `registration_number_ciphertext`,
  `registration_blind_index`, `tax_id_ciphertext`), `vehicles` (no `plate_ciphertext`,
  `plate_blind_index`) and `trusted_contacts` (no `phone_ciphertext`, `phone_blind_index`); the
  `*_masked` columns stay. `sos_partners` no longer grants `integration` or `secret_ref`;
  `prohibited_items` no longer grants `match_terms`. **`select('*')` on these five tables now fails.**
- **`ratings`**: a client reads the ratings it gave and the published ratings about it. A provider's
  published reviews are read through `provider_reviews`.
- **`referrals`**: a blocked referral is no longer readable by the two people in it (staff unchanged).
- **`favorites`**: read by its customer and by super admin only.

### Added
- **`my_rating(p_request_id uuid)`**: the caller's own rating on a job.
- **`provider_reviews(p_provider_id uuid, p_limit integer DEFAULT 20, p_before timestamptz DEFAULT
  NULL)`** -> `(stars, tags, comment, visible_at)`: a provider's published reviews, newest first, at
  most 50 a page, without ids.

### Changed
- **`provider_feed`**: `distance_m` is measured from the pickup as the card shows it (two decimal
  places) and given in 500 m bands, at least 500. `p_radius_m` is rounded up to whole kilometres,
  1 to 50. Same signature.
- **`get_shared_trip`**: the position is the job's own latest location sample, shown while the
  provider is `en_route`, `arrived` or `in_progress`; `updated_at` is that sample's time.
  **`create_trip_share`** needs a job between `paid_held` and `in_progress` (otherwise
  `ERR_JOB_NOT_FOUND`) and caps a link at 240 minutes.
- **`create_request`**: coordinates must be real places (`ERR_INVALID_ARGUMENT`); at most ten
  `p_media_paths`, each an object already uploaded to `request-media` in the caller's own folder and
  named `<1-64 letters, digits or hyphens>.jpg|jpeg|png|webp` (`ERR_INVALID_ARGUMENT`); `scheduled_at`
  at most 92 days ahead.
- **`send_message`**: an offer card's `p_offer_id` must be an offer on the same request; a shared
  location must be a real place. **`set_job_status`** and **`submit_proof`** check coordinates the same
  way; `submit_proof` refuses a device capture time more than a day ahead or more than 30 days old.
- **`submit_kyc_step`** refuses a reference with no object in `kyc-docs` (`ERR_UPLOAD_NOT_FOUND`).
- **`register_vehicle`**: an assigned worker must be a worker of the same business.
  **`invite_member`** refuses the role `owner`. Both `ERR_INVALID_ARGUMENT`.
- **`admin_user_search`** and **`audit_search`** match a literal prefix.
- **Direct writes** (`ERR_INVALID_ARGUMENT`): `profiles.display_name` and
  `provider_profiles.business_name` refuse control characters, direction overrides and spaces alone;
  `profiles.avatar_path` must name an object in the owner's own folder; a verified provider's
  `vehicle_type` and `business_name` change only through the server; rating tags are the six
  `ratingTag*` keys the apps offer, at most six; `user_devices.app_version` is `X.Y.Z` with an
  optional suffix and push tokens are at most 4096 characters. Bounded by NOT VALID checks:
  `calls.quality` (an object, 2 KB), `dispute_evidence.reference` (an object, 4 KB),
  `organizations.contact_email` (254 characters).
- **Storage**: a `request-media` object attached to a request is not deleted by its owner; a
  `job-proofs` upload needs the assigned provider or worker on a job `in_progress` or
  `completed_by_provider`.
**MAJOR**: settling an Ask Suskii turn is the server's alone (`20261218120000`, ADR-0052).
`concierge_record_turn` and `concierge_release_turn` are removed from the client surface and
replaced by `gateway_concierge_record_turn` and `gateway_concierge_release_turn` (service_role
only, the person as `p_user_id`), which the `concierge` Edge Function calls for the person it
verified. No app or website called the removed functions; migration note in `HANDOFF.md`
("2026-12-18 — Ask Suskii settlement server-only"). `concierge_start` and `concierge_begin_turn`
are unchanged.

### Removed (breaking)
- **`concierge_record_turn`** and **`concierge_release_turn`**: the Edge Function settles turns.

**PATCH**: audit 2026-12-17 (`20261217150000`). Scoped staff are now refused outside their
countries by `admin_revoke_user_sessions`, `dispute_queue`, `assign_dispute`, `resolve_dispute`,
`admin_user_summary`, `admin_organization_summary` and `verification_summary` (`ERR_PERMISSION_DENIED`),
and `admin_user_search` only finds people in them. `decide_kyc_step` refuses the admin who onboarded
the account. `create_meetup` and `join_meetup` can raise `ERR_MEET_UNAVAILABLE` and `ERR_MEET_SUSPENDED`.
`meet_swipe` refuses a like from a member on a hold with `ERR_MEET_PROFILE_NOT_FOUND`. Signatures unchanged.

**MINOR**: security pass 2026-12-18 (`20261218160000`–`20261218160400`, ADR-0053). Signatures unchanged.
- **Staff sessions.** Staff powers need a live session and a TOTP code entered in the last 12 hours;
  revoking the session ends them on the next call.
- **Staff country scope.** Scoped staff read and work only inside their countries: tickets
  (`ticket_queue`, `reply_to_ticket`, `update_ticket` → `ERR_TICKET_NOT_FOUND`), ticket messages,
  SOS incidents and partners, `approve_withdrawal` (`ERR_PERMISSION_DENIED`),
  `resolve_payment_exception` (`ERR_PAYMENT_NOT_FOUND`) and staff evidence on a dispute. A ticket is
  assigned only to an enabled agent who covers its country (`ERR_INVALID_ARGUMENT`).
- **Second factor.** `get_kyc_step_payload` asks for a TOTP code under five minutes old (`ERR_REAUTH_REQUIRED`).
- **New `ERR_PRICE_OUT_OF_RANGE` cases.** `add_tip`: no more than the job's price (`tip_max_bps`,
  and `tip_max_minor` per country when set). Offers in a category without its own guardrail are
  held to the country's highest cap, and a country with none takes no offers. Goods money
  (`requests.item_float_minor`) is capped per country (`item_float_max_minor`, else that cap).
- **Other `add_tip` limits.** One live tip a job. None on a `closed` job, and none more than
  `tip_window_days` (7) after confirmation (`ERR_ILLEGAL_TRANSITION`).
- **Rate limits (`ERR_RATE_LIMITED`).** Writes past a person's limit are refused: requests created,
  offers and counter-offers, errand chat messages, tickets, reports, calls started and integrity
  nonces (never for an SOS). An upload past `limits.uploads_per_day.<bucket>` in `avatars`,
  `kyc-docs` or `request-media` is refused by the bucket policy. See `error-codes/codes.json`.
- **Meet.** A store item from an environment other than `production` or `sandbox` gives no access.
- **Payouts, off until configured (`20261218160400`).** `payouts.new_account_hold_hours` holds a
  new payout account: a withdrawal to it is refused with the new `ERR_PAYOUT_ACCOUNT_ON_HOLD`, and
  a job's automatic payout goes to an older verified account or waits. `payouts.require_recent_auth`
  makes adding a payout account, choosing the default and asking for a withdrawal need a sign-in in
  the last five minutes (`ERR_REAUTH_REQUIRED`). Adding an account sends its owner a `system`
  notification (`notification.payout_account.added.title` / `.body`).
- **Added (service_role only).** `gateway_note_invalid_webhook` counts refused webhook signatures.
  Payment webhooks are stored minimised (ADR-0053).

**MINOR**: security pass 2026-12-18, monitoring (`20261218180000`). Stacked on the backend entry
(`20261218160000`–`20261218160400`): it reads the tables that entry adds, so it merges after it. No
client-facing change.
- **Added (service_role only).** `get_cost_alarm` and `get_security_alarm`, read by the `health`
  function's two new scopes, `cost` and `security` (`edge-functions.openapi.yaml`). Each answers
  `{status, checked_at, checks}`, and the security one also `window_minutes`; 503 on `fail`.
- **`get_health`** gains a `meet_moderation_sla` check, read at most as `warn` (`recorded_status`
  keeps a recorded `fail`). The snapshot's shape is unchanged.

**MINOR**: `gateway_refund_begin`, `gateway_refund_unsent` and `gateway_refund_outcome_unknown`
(service_role only): a refund is written down before it is sent and held for a person, as the
payment exception `refund_outcome_unknown`, when its outcome is unknown. `get_health` gains a
`payment_exceptions` check. No client-facing change.

**PATCH**: `meet_rewind` (`20261217130000`) now puts a person passed on an earlier day back into
today's set, so the card it returns can be liked or passed. Before, a pass from yesterday came back
and every `meet_swipe` on it answered `ERR_MEET_PROFILE_NOT_FOUND`. Same signature, same errors.

**MINOR**: `gateway_record_overcharge` (service_role only, `20261217120000`) records a card that paid
more than the price as the payment exception `customer_overcharged`. No client-facing change.

**MAJOR**: direct (cash) payment is removed (owner, 2026-12-15; `20261215130000_remove_direct_payment`,
retiring ADR-0025). Every errand is paid in the app through the Flutterwave checkout, the money is
held until the errand is done, and the provider is paid out after it. Breaking because two
client-callable functions are gone; migration note in `HANDOFF.md` ("2026-12-15 — direct payment
removed"). The migration refuses to run while any direct job is still open.

### Removed (breaking)
- **`confirm_hire`** and **`record_goods_receipt`**. Every hire is `start_payment` (transitions 7, 8
  and 11); goods money is the item float (`submit_float_receipt`, `request_float_top_up`,
  `approve_float_receipt`, `respond_float_top_up`).
- **`countries.config.client.payment_mode = 'direct'`.** The key is stripped from every pack that
  carried it and the CHECK allows only `in_app` or nothing; absent means in the app to every build
  ever shipped. A country that was direct gains `server.payment_providers` and
  `server.payout_providers` `["flutterwave"]` where it named none.
- **`concierge_begin_turn`** no longer returns `payment_mode` (the `concierge` Edge Function is its
  only caller; no app reads it).
- `private.close_direct_jobs` and its cron job, `private.country_payment_mode`, and the triggers
  that refused a payment, a dispute or completion on a direct job.

### Retired, not deleted
- Job transitions **32** (`confirm_hire`) and **33** (a direct job closing after its chat window)
  carry a `retired` field in `state-machines/job.json`: older migrations still contain their
  literal pairs. The server no longer performs them.
- **`ERR_DIRECT_PAYMENT_ONLY`**, **`ERR_PAYMENT_REQUIRED`** and **`ERR_GOODS_OVER_CAP`** have the
  new status `retired` with `retired_in`; `check_preview.py` fails if anything newer than that
  migration raises one again.

### Changed
- **The goods money works end to end in the app.** A provider may upload the receipt photo (the
  `receipts` insert policy now asks `private.may_upload_float_receipt`, since a provider cannot
  read `payments` after `20261208120100`); a job with an item float cannot be marked complete
  before its receipt is filed (`ERR_PROOF_REQUIRED`, detail `float_receipt`); a job confirmed
  without one may file a first receipt or ask a first top-up; a receipt of nothing needs no photo
  (`p_storage_path` NULL when `p_spent_minor` is 0). Once goods are receipted `cancel_job` refuses,
  as it already did after the float was released, and `resolve_dispute` settles the goods money on
  the receipt before deciding the price.
- **A first receipt while disputed, and a day from filing.** `submit_float_receipt` also takes a
  first receipt while the job is disputed from `in_progress`, `completed_by_provider` or
  `confirmed`, so goods bought before a dispute are not settled as nothing bought. New column
  `jobs.item_float_submitted_at` (stamped whenever the receipt changes, by any path); the
  auto-approval sweep counts `float_auto_approve_hours` from the later of completion and filing,
  so a receipt filed late is not released before the customer has seen it.
- **Kept for now** (expand then contract, ADR-0040 §4): `jobs.direct_payment`,
  `goods_spent_minor`, `goods_receipt_path`, `goods_recorded_at`. Nothing writes them and no client
  in this release selects them; a later migration drops them once `min_supported_app_version` has
  passed the builds that still do.
- **Release order: one coordinated cut-over, both ways.** The app and website builds that file
  receipts need `20261215130000` first, since without `may_upload_float_receipt` every receipt
  upload is refused. And the migration needs those builds first: its completion check
  (`requests_require_float_receipt`) stops every installed build from marking a goods errand
  complete, because none of them can file a receipt. So the migration, a `min_supported_app_version`
  that forces the receipt-filing build, the website and the `concierge` function go out together.
**PATCH**: audit 2026-12-14 fixes B.5, B.6, M.2, M.3 and A.4 (`20261215120000`, `…120100`,
`…120300`, `…120350`, `…120400`, `…120410`). No signature changes; regenerated `defined_in` for
`accept_offer`, `counter_offer`, `admin_finance_summary`, `meet_area_map`, `meet_explore` and the
private helpers `is_matched_provider` / `may_read_request_media`. `counter_offer` now lists
`ERR_PICK_ACTIVE`: countering a bid frozen by a pick answers that instead of `ERR_OFFER_EXPIRED`,
and accepting a frozen bid is no longer refused on its original clock. Behaviour: request-media rows
and photos follow one feed-card rule and end when the request closes; `meet_explore`'s `areas`, like
`meet_area_map`, omit areas below `meet.map.min_count` and count only people the viewer can be
shown; `meet.vip.accept_sandbox` ships `false` (only a JSON `true` opts in); a stored
`not_credited` boost is credited by the `meet-owed-boosts` sweep and a replay answers truthfully;
a card success after a decline on the same `tx_ref` is funded or refunded in full (new refund
reason `paid_after_close`), and `admin_finance_summary` counts those collections with their fee.
Also: a picked provider's `decline_offer` now releases the pick whatever reason it names; the
customer is notified of a `paid_after_close` refund with `reason_key` `paid_after_close`; the
service-role `gateway_capture_payment` can answer `refunded` and `already_refunded`; and the
`paid_after_close` refund includes the 5% service charge, a carve-out awaiting the owner under
OD-67. `paid_after_close` is a text reason code, not an enum value, so `enums.json` is unchanged.

**MINOR**: pick, then negotiate (`20261210190000_pick_and_negotiate`). New RPCs `release_pick`
(customer) and `set_related_categories` (super admin); new table `service_category_related`
(read by any signed-in user); new column `requests.picked_thread_id` (and `picked_at`); new codes
`ERR_PICK_ACTIVE`, `ERR_REQUEST_ON_HOLD`. Behaviour: a customer's counter picks that thread and puts
every other bid on hold; `provider_feed` includes related services and hides picked requests; the
fan-out reaches all eligible providers in range, online or not. Additive for older apps, except that
an older app's customer counter on a second provider now fails with `ERR_PICK_ACTIVE`.

**MINOR**: business accounts and country admins (`20261210170000`, `20261210170100`, ADR-0050).
New RPCs `register_business`, `my_business_accounts`, `set_request_business_details` (between
`create_request` and `publish_request`), and for the console `admin_me`, `admin_business_profile`,
`admin_onboarding_authorise`, `admin_onboardings_list`; `gateway_complete_onboarding` is
service_role only. New enum `business_type`, `admin_role` value `country_admin`, tables
`request_business_details` and `admin_onboardings`, columns on `organizations` (company details,
`is_customer`, `is_provider`) and `requests.organization_id`. New Edge Function `admin-onboard`
(admin). New codes `ERR_ALREADY_IN_ORGANIZATION`, `ERR_ORGANIZATION_NOT_VERIFIED`,
`ERR_ORGANIZATION_SUSPENDED`, `ERR_ACCOUNT_EXISTS`. Behaviour change, not a shape change: an
unverified business can no longer open an offer (BU-01). `register_organization` is unchanged.

**MINOR**: paid Meet boosts (`20261210120000_meet_paid_boosts`, ADR-0047). `meet_boost_status()` also
returns `paid_enabled` (boolean); `active_until` now runs to the end of a paid boost queued behind
the running one. New table `meet_boost_purchases`, readable by its buyer only (product, minutes,
environment, status, refund outcome, dates). `meet-subscription` takes a second action,
`boost_sync` with `transaction_id`, answering `{ outcome, boost }`. `gateway_meet_boost_purchase_apply`
is service_role only. Additive: older apps are unaffected.

**PATCH**: wave-1 country packs (`20261210130000_wave1_country_packs`, ADR-0048). Data only, plus
one restated function. GH, KE, UG, ZA and the new CI (currency XOF, exponent 0, calling code 225) carry
`payment_mode` `in_app`, `sign_in_methods`, `payment_methods`, `emergency_numbers` and, for KE and UG,
`mobile_money_networks`; `get_bootstrap` serves them once a country is opened. `add_payout_account` keeps
its signature and grants and also accepts a Kenyan M-Pesa number in local form (07… or 01…), stored
as 254…; a mobile money rail is refused in GH, UG, ZA and CI, which name no operator yet.

**PATCH**: `concierge_begin_turn` (`20261209120000_ask_suskii_payment_mode`) also returns
`payment_mode` (`in_app` or `direct`, from `private.country_payment_mode`). It is called by the
`concierge` Edge Function only; no app reads it. Same signature and grants.

**MINOR**: Ask Suskii v3 (`20261208120800_ask_suskii_open_page`, ADR-0046). An app that sends
`client_actions: 3` to the `concierge` function may receive `proposed_action = 'open_page:<key>'`, where
`<key>` is one of 42 pages listed in the function's `knowledge.ts` and in the `ai_messages` CHECK; the
mobile app keeps the same list (`concierge_pages.dart`, tested against the migration). Older apps
are sent nothing new. Also data only: `countries.commission_rate_bps` is 1000 everywhere
(`20261208120700`), matching the 10% payments already charge (ADR-0034), so `get_bootstrap` no longer
reports 12.5%.

**PATCH**: review fixes (`20261208120500_review_money_fixes`, `20261208120600_meet_sync_claim`). No
signature changed. `admin_overview`'s held figure is now price plus service charge (as
`admin_finance_summary`); `record_chargeback` refuses with `ERR_CHARGEBACK_NEEDS_REVIEW` when a dispute
decision or a cancellation already released the hold, and can reverse a tip; a withdrawal whose named
payout account was archived fails with `rejection_reason_key = 'withdrawal_account_invalid'` instead of
retrying for ever; `gateway_meet_claim_sync` (service_role only) throttles RevenueCat syncs per member.

**MAJOR**: the customer service charge and payment methods per country (ADR-0040, ADR-0041; owner
2026-12-07 and 2026-12-08; `20261208120000` … `20261208120300`), with instant withdrawals
(`20261208120400`, ADR-0042) released alongside. Breaking only in who may read a payment; migration
note in `HANDOFF.md` (2026-12-08, "customer service charge and payment methods per country").

### Changed (breaking)
- **`payments` and `refunds` are the payer's records.** A job's provider no longer reads them (a
  provider's figures are `get_job_earnings`, which never carry the customer's service charge). A
  provider screen that read a payment gets no rows; the job's status (`paid_held`) says the same.
- **`start_payment`** refuses a method the country's pack does not name (`ERR_INVALID_ARGUMENT`):
  Nigeria takes `card`, `bank_transfer`, `ussd`; Rwanda `mobile_money`, `card`. Its `amount_minor`
  now includes the service charge.

### Changed
- **A withdrawal leaves when it is approved** (`20261208120400`, ADR-0042): below the country's
  single-approver threshold `request_withdrawal` starts the transfer at once, above it the last
  approval does. The payout goes to the account the withdrawal names, not the default. No signature
  changed; the separate instant-payout entry in the apps is gone, since every withdrawal is now
  instant.

### Added
- **`get_payment_quote(p_request_id, p_promo_code DEFAULT NULL)`** → `price_minor, discount_minor,
  service_charge_bps, service_charge_minor, float_minor, float_surcharge_minor, total_minor,
  currency`: the customer's lines before paying, checked exactly as `start_payment` checks them.
  Replaces `preview_promo` for the apps (which stays, for older apps).
- **`get_job_earnings(p_request_ids uuid[])`** → the provider's side (price, commission rate and
  amount, net, fees, tip) for the caller's own jobs, at most 200 ids.
- **`payments.service_charge_bps`**, **`payments.service_charge_minor`** (payer-readable).
- **`get_bootstrap`** `country_pack.client.payment_methods` and `mobile_money_networks`.
- **`admin_finance_summary`** appends `service_charge_minor, commission_revenue_minor,
  service_charge_revenue_minor, processing_fees_minor, net_revenue_minor`;
  **`dispute_resolution_quote`** appends `service_charge_refund_minor, customer_refund_minor,
  service_charge_kept_minor, promo_minor`. Existing columns unchanged.
- Ledger account type **`service_charge_revenue`**.

### Fixed
- A failed or expired payment releases its promo redemption and budget (`20261208120300`), so a
  customer whose card was declined can use the code on the retry.
- `resolve_dispute` can resolve a dispute on a promo job (its postings did not balance).

**MINOR**: Meet Explore (`20261206170000_meet_explore`, ADR-0038). Additive.

### Added
- `meet_explore(tab, offset, limit) → {spotlight, items, next_offset, refreshes_at, areas}`; the `explore` card shape.
- `meet_featured(limit)`, `meet_activity_counts()`, `meet_set_basics(basics, sensitive_consent)`, `meet_set_mood(mood)`.
- Cards carry `online`, `km` and `mood`. Full cards carry `basics`, `languages`, `zodiac` and `viewer_zodiac`.
- `meet_get_profile` on another member also carries `conversation_id` (the open chat the two share, else null) and `reach` (`sent`, `received`, `not_accepted` or null), so Send message can open the chat or say a request is waiting instead of sending one the server refuses as not found.
- Remote config `meet.presence`, `meet.explore`, `meet.moods`.

**MINOR**: Meet tier perks (`20261206160000_meet_perks`, ADR-0037). Additive.

### Added
- `meet_member_prefs()`, `meet_set_member_prefs(p_prefs)`: browse_privately, show_vip_badge, allow_requests, chat_theme (+ effective_theme, themes).
- `meet_rewind(key)`, `meet_likes_received(limit)`, `meet_boost(key)`, `meet_boost_status()`, `meet_profile_visitors(limit)`, `meet_discover_tab(tab, limit)`, `meet_area_map()`.
- `meet_send_reach_request(key, profile_id, message)`, `meet_reach_requests(box)`, `meet_respond_reach_request(key, request_id, accept)`.
- Cards carry `vip`; daily-set cards carry `spotlight`.
- Errors `ERR_MEET_PERK_REQUIRED`, `ERR_MEET_NOTHING_TO_REWIND`, `ERR_MEET_BOOST_UNAVAILABLE`, `ERR_MEET_REACH_NOT_FOUND`.
- Notification keys `notification.meet.reach.*`, `notification.meet.reach_accepted.*` (the app maps them).
- Remote config `meet.boost`, `meet.reach`, `meet.rewind`, `meet.visitors`, `meet.map`, `meet.chat_themes`.

### Changed
- `meet_messages.peer_last_read_id` is NULL unless the reader has `read_receipts` (VIP).
- New conversations a day by tier: member 20, Premium 50, Gold 100.

**MINOR**: Meet subscription tiers Premium, Gold and VIP (`20261206150000_meet_tiers`, ADR-0036). Additive.

### Added
- **`my_meet_entitlements() → jsonb`** `{entitlements: [...], perks: [...], subscriptions: [{entitlement,
  active, status, store, product_id, environment, current_period_ends_at, will_renew}]}`. Gold
  includes Premium, so a Gold member's `entitlements` lists both.
- **`meet_subscriptions.entitlement`** is readable; the table holds one row per entitlement.
- Remote config **`meet.tiers`** (client-visible): the perks each tier unlocks.

### Changed
- `my_meet_subscription()` reads the `vip` row only. VIP no longer lifts likes and winks; Premium and Gold do.

**MINOR**: Meet VIP through Google Play Billing, Apple IAP and RevenueCat
(`20261206120000_meet_vip_revenuecat`, ADR-0035, owner 2026-12-05). Additive only.

### Added
- **`meet_billing_customer_ref() → uuid`**: the caller's RevenueCat app user id, minted on first
  call and stable. The app passes it to `Purchases.logIn` before any purchase.
- **`my_meet_subscription() → (is_vip, status, store, product_id, environment,
  current_period_ends_at, will_renew)`**: always one row; `is_vip` is the server's verdict.
- **`meet_subscriptions`** (own row, column read): `gives_access`, `status`, `store`,
  `product_id`, `environment`, `auto_renewal_status`, `current_period_ends_at`, `checked_at`.
- Edge Function **`meet-subscription`** `{action: "sync"}` (app, user session) and
  **`revenuecat-webhook`** (RevenueCat only). See `edge-functions.openapi.yaml`.
- Error code **`ERR_SUBSCRIPTIONS_UNAVAILABLE`** (503, retryable).
- `webhook_events.gateway` accepts `revenuecat`.

**MAJOR**: in-app payments through Flutterwave (`20261205120000_flutterwave_payments`, ADR-0034,
owner 2026-12-05). Breaking for one function only, which no client had ever called successfully;
migration note in `HANDOFF.md` (2026-12-05).

### Changed (breaking)
- **`add_payout_account(p_idempotency_key, p_rail, p_institution_code, p_institution_name,
  p_account_number, p_holder_name, p_make_default DEFAULT true) → uuid`** replaces the Phase 5
  signature that took `bytea` ciphertext and a blind index. The plain number goes over TLS and is
  sealed in the database. Validates per country (a Nigerian bank account is ten digits; a Rwandan
  mobile money number is `07xxxxxxxx` or `2507xxxxxxxx`, stored in the international form) and
  that a mobile money operator is one the country names. `ERR_INVALID_ARGUMENT` for a bad number, an
  operator not offered or the same account twice; `ERR_RATE_LIMITED` past five live accounts or three
  new ones a day. Re-adding an archived account brings it back unverified.

### Added
- **`archive_payout_account(p_payout_account_id)`** and **`set_default_payout_account(p_payout_account_id)`**
  (`ERR_PAYOUT_ACCOUNT_NOT_FOUND`).
- **`payout_accounts`** columns readable by the owner: `account_masked`, `institution_name`,
  `archived_at`, `name_check` (`matched` | `not_available` | `failed` | NULL while checking).
  `not_available` means the gateway has no name enquiry there (Rwanda): usable, but the app should
  ask the provider to check the number.
- **`payment_exceptions`** (finance and super admin read) and **`resolve_payment_exception(p_exception_id, p_resolution)`**.
- **`admin_finance_summary(p_from, p_to, p_country)`**: per country and currency, collected, gateway
  fees, commission, provider share, refunds, payouts and money held.
- **Edge Function `/payments-client`**, the second function an app calls: `checkout`, `verify`,
  `institutions` (see `edge-functions.openapi.yaml`).
- `payments.gateway_charge_id`, `payments.last_reconciled_at`, `payouts.gateway_transfer_id`,
  `payouts.last_reconciled_at`, `jobs.gateway_fee_bearer` (server-side columns; see `db-types`).

### Changed (data)
- `remote_config.commission_rate_bps` is **1000** (10%) and `gateway_fee_bearer` is `platform`: a
  job paid from now on leaves the provider exactly 90%. Clients must read commission and net from the
  job, never compute 12.5%.
- `ERR_PAYMENT_TTL_EXPIRED` is now raised (by `/payments-client`), HTTP 409.


**MINOR**: the country follows the person (`20261203140000_change_country`, owner 2026-12-03).
Additive: two new functions and one new error code.

### Added
- **`change_my_country(p_idempotency_key, p_country_code)`** moves the caller's profile to another
  open country and returns `{country_code, changed}`. Refused with **`ERR_COUNTRY_CHANGE_BLOCKED`**
  while the caller has a request past draft, a job or an open offer that is not finished. The Meet
  profile moves too: its area is cleared and must be set again, the cached deck is dropped, and a
  profile that was visible is shown again on its first activation in the new country.
- **`country_at_point(p_lat, p_lng)`** returns the open country a GPS point is in (nearest city of
  an open country within 1,000 km), or NULL.

**MINOR**: English only (`20261203120000_english_only`, ADR-0032, owner 2026-12-01). No
function, table, column or enum changes; what changes is data a client reads.

### Changed
- **`countries.supported_languages`** no longer contains `pcm` anywhere (it was `['en', 'pcm']` for NG),
  so `get_bootstrap`'s `supported_languages` is `['en']`. A profile, sign-up or `set_initial_country`
  asking for `pcm` gets English; an UPDATE of `profiles.language` to `pcm` raises
  `ERR_LANGUAGE_NOT_SUPPORTED`. Existing `pcm` profiles are moved to `en`.
- **`remote_config.voice_languages`** is `{"en": true}` (the `pcm` key is removed).
- **`/concierge`** answers in English and records `language: "en"` whatever the client or the model
  says. `ai_conversations.language` and `ai_messages.language` still accept `pcm`, so an older build is
  answered rather than refused.
- **`/geocode`**: the `language` field's description no longer suggests `pcm`; behaviour unchanged.

**MINOR**: Ask Suskii's cards (`20261202140000_ask_suskii_actions`, owner brief 2026-12-01).
Additive: a client that sends nothing new gets exactly what it got before.

### Added
- **`/concierge` request field `client_actions`** (`edge-functions.openapi.yaml`). An app that
  sends `2` may receive five more `proposed_action` values: `show_publish_card` (the draft is
  complete; the app shows it with a map pin and a Post button, and the customer's tap calls
  `create_request` then `publish_request`, one idempotency key each per draft), `open_requests`,
  `open_request` (with the new `action_target`), `open_support` and `open_settings`. Every one is a
  card the customer taps; `publish_request` stays on the AI deny list. Without the field the
  function sends the three actions, the prompt (`concierge/v1`) and the tools it always did.
- **`ai_messages.action_target`** (uuid, readable by the owner): the request `open_request` opens.
  `concierge_record_turn` keeps it only for a request the caller owns and otherwise stores
  `open_requests` instead; it gains `p_action_target uuid DEFAULT NULL` (dropped and recreated, so
  the deployed function, which never sends it, keeps working).
- **`concierge_recent_requests()`** (SECURITY INVOKER, `authenticated`): the caller's five latest
  requests, behind the concierge tool `find_my_requests` (on `services/ai/tools/allowlist.json`).

### Fixed
- Both clients read a concierge draft's service by `category_key`, as the catalogue and
  `create_request` name it. They read `category_id` (a uuid), so a handoff opened the form with no
  service chosen and the draft card called every errand custom.

**MINOR**: the home place and reverse geocoding (sign-in redesign, 2026-12-01). Additive.

### Added
- **`set_home_place(p_idempotency_key, p_label, p_lat, p_lng)`** and **`my_home_place()`**
  (`20261202130000_home_place`): the customer's home address is a saved place marked
  `is_home` (one per account, partial unique index). Setting it again moves the same row, so its
  access note survives. `saved_places.is_home` is readable, not client-writable.
- **Edge Function `/geocode`** (`edge-functions.openapi.yaml`): reverse geocoding through the
  Google Geocoding API with a server-side key, for the app and the website. `503
  ERR_FEATURE_UNAVAILABLE` until `GOOGLE_GEOCODING_API_KEY` is set; clients fall back to typing.
- **`consume_geocode_quota(p_user_id)`** (`20261202130100_geocode_quota`, `service_role` only) and
  **`ERR_RATE_LIMITED`** (429): `/geocode` allows each account `geocode.hourly_per_user` calls per
  clock hour (default 30), because every call spends the paid Google quota and accounts are free.

**MINOR**: Meet for everyone (ADR-0031, `20261202120000_meet_public_auto_approve`). No function
signature, grant or return shape changes; behaviour does.

### Changed
- **Photos are approved automatically in Nigeria and Rwanda.** A photo that `meet_submit_photo`
  answered as `processing` reads `approved` in `meet_get_my_profile` as soon as the media worker
  has processed it, with no `pending_review` step and no case. A photo status goes `live` the same
  way unless its caption was held. `pending_review` remains a valid state wherever
  `meet.photos.auto_approve` is off. Fixture: `fixtures/meet/held-photo.json`
  (`auto_approved_ng_rw`).
- **A held profile's own `held` flag ignores the new `report_threshold` hold**, as it already
  ignored a child-safety report's hold (`meet_get_state().profile.held`,
  `meet_get_my_profile().profile.held`).
- `meet_get_state` is restated (`defined_in` moves in `rpc-catalog/index.json`); its shape is the same.
- **`meet_get_state().v5` is `false` in a country that is not ready** while `meet.v5` is general
  (not testers-only): photos there are neither approved automatically nor reviewed by staffed
  moderators, or its child-safety and guidelines pages are not published. The bootstrap's
  `feature_flags["meet.v5"]` still reports the raw flag, so an app must decide on
  `meet_get_state`, as it already does.
- `get_safety_alarm()` (service role only) gains `meet_child_safety_open` and
  `meet_child_safety_oldest_seconds`, and fails while either SOS or Meet child-safety work waits.

### Added
- **Remote config** `meet.photos.auto_approve` (client-visible boolean: global `false`, NG and RW
  `true`) and `meet.reports.auto_hold` (server only: `distinct_reporters`, `window_days`,
  `min_reporter_age_days`). An app may read the first to choose copy; it
  must never decide anything on it, since the server already has.

**MINOR**: Meet v5 M1 (planned 2.7.0). Additive, and dark: nothing an app reads today changed shape,
and 1.4.0 calls nothing here.

### Added
- **Enum values** (`20261126120000_meet_v5_enum_values`): `notification_kind` gains `meet_like`,
  `meet_match`, `meet_message`, `meet_reminder` and `meet_account` (after `call_missed`; none is
  urgent); `admin_role` gains `meet_moderator`; `consent_kind` gains `meet_terms` and
  `meet_sensitive_data`. Regenerated into `enums.json`, `notifications.kind`, `record_consent`'s
  `p_kind` and `admin_staff_list`'s `roles`. No row carries a new notification kind until M1-PR5.
  The Meet RPCs record the two consents from M1-PR3, and `record_consent` refuses them (below).
- **The M1 contract skeleton** (`20261126120100_meet_v5_contract`): all 46 client and 18 admin
  functions of design §4.2 and §4.3, with their final arguments, return shapes and grants
  (`authenticated` only). **60 are stubs**: each raises `ERR_FEATURE_UNAVAILABLE` and does nothing
  else until its PR lands, and its catalogue entry carries `"not_built": true`, which disappears
  when it is built. Admin stubs already apply their roles and, for a change, the five-minute TOTP
  step-up, so `requires` is final. Build against the shapes now; treat `ERR_FEATURE_UNAVAILABLE`
  from any Meet function, `meet_get_state` included, as "Meet v5 is off for this person" and
  show today's meet-ups page. Row sets that §4 describes field by field are `TABLE` columns, a
  card being one `profile` object as in `fixtures/meet/expiring-match.json`; the admin queues §4
  leaves open return `jsonb` rows, fixed by the PR that builds them.
- **Built for real**: `admin_meet_readiness()` (the m1, m2_testers and m2 checklist, with `gates`
  saying which enable each item holds back), `admin_meet_set_readiness(p_idempotency_key, p_item,
  p_done, p_note)`, `admin_meet_testers(p_limit)` and `admin_meet_set_tester(p_idempotency_key,
  p_user_id, p_on, p_note)`. Super admin, aal2, a fresh TOTP code for a change, audited; an
  automatic item (`meet_moderators_staffed`, `rtdn_test_received`) cannot be ticked by hand.
- **Flags**, all off: `meet.v5` (payload `{"testers_only": true}`, rollout 0), `meet.discovery`,
  `meet.nearby`, `meet.chat`, `meet.statuses`, `meet.games`, `meet.photo_verification`. They
  appear in `get_bootstrap()`'s `feature_flags`, which evaluates each row alone, without
  testers-only or the `meet.v5` umbrella: **never gate Meet on bootstrap**; read
  `meet_get_state().features`. 1.4.0 ignores the keys.
- **Remote config**: the 23 client-visible M1 keys of design §3.3 (`meet.min_age`,
  `meet.guidelines_version`, `meet.min_client_version`, the discovery, nearby, limits, match,
  photo, status and game values) now arrive in `get_bootstrap()`'s `remote_config`.
- **Errors**: `ERR_MEET_NOT_READY` (implemented: a guarded flag switched on before the readiness
  checklist allows; the detail lists what is missing) and `ERR_MEET_ELIGIBILITY_REQUIRED`
  (implemented, from the access check every Meet client RPC runs first, so it is not in the
  per-RPC lists), `ERR_MEET_UNDER_AGE` (client), and 25 more `ERR_MEET_*` codes reserved as
  planned for the functions still stubbed. `ERR_FEATURE_UNAVAILABLE` and `ERR_COUNTRY_NOT_SET`
  note that the Meet access check raises them too.

- **Identity, eligibility and media built** (`20261126120200_meet_v5_identity`, M1-PR3). Sixteen
  stubs now have bodies, with the signatures, return shapes and grants unchanged, and lose
  `not_built`: `meet_get_state`, `meet_check_in`, `meet_accept_guidelines`, `meet_save_profile`,
  `meet_set_area`, `meet_set_discovery_prefs`, `meet_get_my_profile`, `meet_submit_photo`,
  `meet_remove_photo`, `meet_reorder_photos`, `meet_save_prompt`, `meet_remove_prompt`,
  `meet_set_discoverable`, `meet_pause`, `meet_set_privacy` and `meet_delete_profile`. What to
  build against:
  - `meet_check_in` returns `{status: 'eligible'|'refused'|'unavailable', age}` and never raises a
    refusal; map `refused` to `ERR_MEET_UNDER_AGE` and do not offer to re-enter the date. The age is
    computed in the person's time zone; the date is set once (`ERR_MEET_AGE_ALREADY_SET`).
  - `meet_get_state` with Meet off returns `{v5: false, ...}` with every other field null or empty,
    instead of raising. `eligibility` is `none`, `eligible`, `refused` or `unavailable`;
    `profile.completeness` lists the open steps of `photo`, `area`, `bio`, `interests`, `prompt`;
    `restrictions`, `suspension` and `unread` are empty or zero until M1-PR4 to M1-PR6 fill them.
  - `meet_save_profile` returns the owner's profile object (`id`, `first_name`, `bio`, `intent`,
    `gender`, `show_gender`, `interests`, `area {label, city_code, set_at}`, `status`,
    `discoverable`, `paused`, `verified`, `held`, `text_moderation`, `completeness`, `version`).
    NULL leaves a field alone; an empty bio or gender clears it. First name, bio and prompt answers
    are screened before anything is written: `ERR_MEET_CONTACT_NOT_ALLOWED`,
    `ERR_MEET_SOLICITATION_NOT_ALLOWED` or `ERR_CONTENT_NOT_ALLOWED`; a hold saves the text with
    `text_moderation: 'held'`.
  - `meet_get_my_profile` returns `{profile, photos, prompts, prefs, privacy, catalogue}`. Each photo
    adds `failure_reason` (`not_found`, `bad_type`, `corrupt`, `animated`, `too_large`,
    `bad_dimensions`) to the fields of `fixtures/meet/held-photo.json`; `catalogue` is
    `{interests[], prompts[]}`, the active keys the onboarding offers (labels are l10n keys).
  - Photos: upload the 1080 px photo and the 320 px thumbnail to `meet-inbox/<uid>/<uuid>.<ext>`,
    then call `meet_submit_photo`; the answer is `processing`, and `meet_get_my_profile` shows the
    photo moving to `pending_review` and then `approved` or `rejected`. A taken position is
    `ERR_MEET_PHOTO_LIMIT` (detail `position taken`); a rejected or failed photo's position takes a
    new one. Read media with the session bearer from
    `/storage/v1/object/authenticated/meet-media/<path>`, never a signed or public URL.
  - `meet_set_area` returns `{area_label, city_code}` and keeps only a ~5 km cell; once every 6 hours
    (`ERR_MEET_RATE_LIMITED`), with the `location` consent.
- **Tables, all functions-only** (no client privilege on any): `meet_eligibility`,
  `meet_age_refusal_devices`, `meet_profiles`, `meet_discovery_prefs`, `meet_photos`,
  `meet_prompts`, `meet_interest_keys` (30) and `meet_prompt_keys` (20). None appears in
  `db-types/tables.json`, which lists client-readable tables only.
- **Buckets** (`storage/buckets.json`): `meet-inbox` (8 MB, upload into your own folder only, never
  readable), `meet-media` (5 MB, read through the policy, written by the worker only) and
  `meet-verify` (5 MB JPEG, upload only, with `meet.photo_verification`).
- **Edge Function `meet-media-worker`** (`edge-functions.openapi.yaml`): worker key only, not
  callable by an app. `storage-worker` gains the `storage.erase_object` event. The service-role
  `gateway_meet_media_ingested` and `gateway_meet_media_failed` are its reports.
- **`legal_documents.type`** gains `meet_guidelines`, `meet_terms`, `meet_reward_rules` and
  `child_safety`. No row yet: each page gets one when it is live.
- **Errors**: `ERR_MEET_UNAVAILABLE`, `ERR_MEET_AGE_ALREADY_SET`, `ERR_MEET_GUIDELINES_OUTDATED`,
  `ERR_MEET_RATE_LIMITED`, `ERR_MEET_PROFILE_INCOMPLETE`, `ERR_MEET_PHOTO_LIMIT`,
  `ERR_MEET_PHOTO_NOT_FOUND`, `ERR_MEET_CONTACT_NOT_ALLOWED` and `ERR_MEET_SOLICITATION_NOT_ALLOWED`
  move from planned to implemented. Several come from the access check or the screening trigger,
  so the per-RPC lists do not show them; each code's description says where it is raised.
- **From the review of M1-PR3** (same migration, before release), what an app must know:
  - **The ways out stay open.** `meet_pause(true)`, `meet_set_discoverable(false)`,
    `meet_set_privacy`, `meet_remove_photo`, `meet_remove_prompt` and `meet_delete_profile` work for
    somebody every other Meet function refuses with `ERR_MEET_UNAVAILABLE` or
    `ERR_MEET_GUIDELINES_OUTDATED`. Offer them on those screens (and on the website, D1). Coming
    back (`meet_pause(false)`, `meet_set_discoverable(true)`) still needs full access. Meanwhile
    that person is shown to nobody and fetches nobody's photos, so **a new guidelines version hides
    everybody until they accept it**.
  - **`meet_check_in` on a barred phone, or one that failed integrity, answers `unavailable` for
    every date**, an under-18 one included; the refusal is still recorded, so `meet_get_state` then
    says `refused`. `-infinity` and `infinity` are `ERR_INVALID_ARGUMENT`.
  - **A signed URL for `meet-media` is refused** to everybody but Meet staff in scope: Storage's
    sign endpoints answer as if the object did not exist. Read through
    `/storage/v1/object/authenticated/meet-media/<path>` as before.
  - **The inbox holds at most `2 × (meet.photos.max + 1)` files per person** (14 by default); a
    further upload is refused by the bucket policy (Storage's 403). Submit what you upload, and
    re-use an uploaded path on retry rather than uploading again. Files left unsubmitted are erased
    after a day.
  - **A first name may carry up to two combining accents per letter**, so a Yoruba name with a
    tone over ọ or ẹ is accepted after NFC.
  - **The interim contact screen** also removes every invisible (default-ignorable) character and
    treats any punctuation, symbol or emoji between digits as part of the run.
  - **`storage/buckets.json`** now publishes `allowed_mime_types` for `meet-inbox` and `meet-media`
    (jpeg, png, webp); the buckets always had them.
  - **`fixtures/meet/contact_filter_cases.json`** gains 18 vectors (367): invisible characters
    inside numbers, emails and links (`digits-obfuscated-027` … `-038`, `email-020`, `email-021`,
    `link-025`), commas and a look-alike letter inside a run (`-039`, `-040`), and one guard
    (`negative-068`). The mock ports should run them.
- **Safety built** (`20261126120300_meet_v5_safety`, M1-PR4). Fifteen stubs now have bodies, with
  the signatures, return shapes and grants unchanged, and lose `not_built`: `meet_report`,
  `meet_block`, `meet_unblock`, `meet_blocked_profiles`, and the console's
  `admin_meet_moderation_queue`, `admin_meet_decide_case`, `admin_meet_decide_photo`,
  `admin_meet_report_queue`, `admin_meet_report_detail`, `admin_meet_resolve_report`,
  `admin_meet_suspend`, `admin_meet_approve_ban`, `admin_meet_lift_suspension`,
  `admin_meet_correct_birth_date` and `admin_meet_user_summary`. What to build against:
  - **The safety verbs work for a suspended member** and one with outdated guidelines: report,
    block, unblock and the blocked list are never refused for those. `meet_report(key, kind, id,
    reason, details, block)` returns `{report_id}`; the subject is resolved on the server
    (`meet_profile`, `meet_photo` and `meet_prompt` today; messages, statuses and game answers with
    M1-PR6 and M1-PR7), and `none` with `child_safety` is the concern with no subject. Reports are
    capped at `meet.limits.reports_per_day` (`ERR_MEET_RATE_LIMITED`). An unknown or removed
    subject is `ERR_MEET_PROFILE_NOT_FOUND`; your own is `ERR_INVALID_ARGUMENT`. Nothing tells
    the subject, and nothing lets the reporter read a report back: show the confirmation from
    design §8.4 and stop.
  - **`meet_blocked_profiles()`** lists Meet blocks by Meet profile id. A Meet block is a block in
    errands too (OD-52), and the `blocks` table no longer shows its blocker a Meet block (below).
  - **`meet_get_state`** now fills `restrictions` (`[{scope, ends_at}]`) and `suspension`
    (`{ends_at}`, `ends_at` null for a permanent ban). `ERR_MEET_SUSPENDED` comes from every other
    Meet function while a suspension runs; the ways out (pause, hide, privacy, remove a photo or
    prompt, delete the profile) stay open, as for `ERR_MEET_UNAVAILABLE`.
  - **The console**: `admin_meet_moderation_queue` returns rows ordered by priority (1 child
    safety, 2 reports, 3 a first photo, 4 other photos, 5 text) and SLA, with `content` (`{bio,
    first_name, text_moderation}`, `{prompt_key, text, moderation}` or `{media_path, thumb_path,
    status, position}`) and `context`; `admin_meet_report_queue` and `admin_meet_report_detail`
    return `jsonb` (fields in the migration's comments), the detail's `evidence.media` being
    `meet-media` paths to sign for at most 300 s. `admin_meet_decide_photo` takes a reason from
    the `meet_photos.reason_code` list to reject; `underage_appearance` holds the profile and opens
    a priority-1 review. `admin_meet_resolve_report` outcomes: `dismissed`, `content_removed`,
    `warned`, `restricted` (messages and new conversations for `meet.moderation.restrict_hours`),
    `suspended` (against a suspension already made) and `escalated`; a report of asking for money
    or a scam cannot be `warned`, `restricted` or `content_removed` (§8.8). `admin_meet_suspend`
    returns `{suspension_id, approval_id}`; `p_until` null asks for a permanent ban, which
    `admin_meet_approve_ban` by a second super admin completes. Nobody decides a case, photo or
    report about themselves (`ERR_PERMISSION_DENIED`), and nobody reads one either: the queues
    leave out the caller's own, `admin_meet_report_detail` answers `ERR_MEET_REPORT_NOT_FOUND`
    for a report about the caller, and `admin_meet_user_summary` of oneself is
    `ERR_PROFILE_NOT_FOUND` for a meet moderator or super admin (a support agent still gets the
    three fields).
- **Tables, all functions-only**: `meet_text_rules` and `meet_number_words` (the filter's
  reference data, every row `[A]`), `meet_safety_events` (partitioned monthly, kept three
  months, no content), `meet_restrictions`, `meet_suspensions`, `meet_banned_devices`,
  `meet_reports` and `meet_report_evidence`. None is in `db-types/tables.json`.
- **The contact filter in full** (design §8.2), the same for profile text and, from M1-PR6, for
  chat: number words in English, Pidgin, Yoruba, Igbo and Hausa (`[A]`, OD-50), "double" and
  "triple", letters for digits beside a digit, emails written or spelled, links, a handle next to
  a platform word, mail provider or contact phrase, and the restricted terms by surface. Two
  answers to the questions the fixture left open: **a time or a price does not join another run
  across a word** ("10:30 or 11:00" and "N20,000 or N30,000" pass), and **a date gets no
  exemption** ("12/05/1999" blocks; "12 May 1999" passes). A blocked message never becomes a
  digit tail. `fixtures/meet/contact_filter_cases.json` gains 13 vectors (380) and a sequence
  (8): the mocks should run them.
  - **Review of M1-PR4**, before merge, the same migration: one or two letters glued between
    digits separate them ("080a312b345c67" blocks); a run goes on across groups each one word
    apart and ends only at two words in a row ("080 and 312 and 345 and 67" blocks), which widens
    design §8.2 step 2's "at most one filler word"; the tail is the group before the next message's
    first, so "080", "and 312", "and 4567" blocks on the third; the exemption belongs to a **lone**
    time or price (a price with other digits glued to it joins, a time is h:mm with hours to 23 and
    minutes to 59), and two of them joined only by a range mark are two ("10:30-11:30",
    "N5,000-N10,000" pass; a third keeps them joined); an `@` before 3 to 30 characters is
    handle-shaped, so "my ig is @adaobi" blocks while a bare "@adaobi" does not; and "sugardaddy",
    "sugarmummy", "sugarmommy" and "sugarbaby" join the sugar-dating rule (`[A]`). The fixture
    gains 26 vectors (406) and 5 sequences (13), two of them accepted false positives
    ("N5,000-10,000" and "from 2015 to 2019").
- **Errors**: `ERR_MEET_SUSPENDED`, `ERR_MEET_PROFILE_NOT_FOUND`, `ERR_MEET_REPORT_NOT_FOUND` and
  `ERR_MEET_SUSPENSION_NOT_FOUND` move from planned to implemented; `ERR_SOURCE_MISSING` is new
  (internal, `storage-worker`). `ERR_MEET_RESTRICTED` stays planned: the restrictions exist, and
  the functions they hold back raise it from M1-PR5 and M1-PR6.
- **`storage-worker`** gains `storage.copy_object` (a Meet photo copied into its profile's
  `e/<report_id>/` evidence folder), and a `meet-media` folder sweep leaves `e/` alone and first
  makes the copies its `preserve` list names. Worker key only; nothing an app calls. Since the
  review, a `storage.erase_object` of a reported photo carries `preserve` too, and a copy that
  fails for a retryable reason fails the erasure, so no order the worker meets the events in can
  erase a reported photo before its copy exists.
- **Review of M1-PR4** (same migration, before merge), beyond the filter. **`held` in
  `meet_get_state().profile` and the owner's profile object no longer includes the discovery hold
  an `underage` or `child_safety` report puts on its subject**: it is a moderation hold or held
  text only, so a report changes nothing its subject can see (D25); the profile is out of
  discovery all the same. Editing held text, or any prompt answer, closes the open case about the
  old words as superseded (overturned, no reviewer, no notice) instead of letting a later decision
  act on the new ones. An escalated report is resolved only by a super admin
  (`ERR_PERMISSION_DENIED` for a meet moderator), nobody decides a case or photo their own report
  is about, a `meet_ban` approval is not read by the person it names, a permanent ban keeps every
  phone of the person barred whatever happens to another suspension, and lifting a suspension
  passes its phone bar to whichever suspension still running on that phone ends last. Every
  `meet_safety_events` partition, the ones the daily job makes included, grants nothing to any
  role, the service role included.
- **Discovery, Nearby and matches built** (`20261126120400_meet_v5_discovery`, M1-PR5). Eight
  stubs now have bodies, with the signatures, return shapes and grants unchanged, and lose
  `not_built`: `meet_daily_set`, `meet_get_profile`, `meet_nearby`, `meet_swipe`,
  `meet_send_signal`, `meet_likes_summary`, `meet_matches` and `meet_unmatch`. What to build
  against:
  - **`meet_daily_set()`** returns today's cards in order, as in `fixtures/meet/daily-set.json`,
    plus `gender` (null unless its owner shows it) and `bio`; `daily_answer` is null until M1-PR7
    and `tags` is a subset of `verified` and `new_here` (`popular` is M2's). The set is built once
    on the first call of the caller's local day and shrinks as the caller acts; an empty answer
    means "that's today's faces". It needs an active profile: `ERR_MEET_PROFILE_INCOMPLETE` means
    no approved photo or no area yet (no profile, no set).
  - **Distances are bands**: `distance_band` is `under_5`, `5_10`, `10_25`, `25_50` or `over_50`
    (from `meet.discovery.distance_bands_km`, whose first band is never below the 5 km cell), with
    `area_label` (a city name). There is never a distance, a position or "online now"; `active` is
    `today`, `this_week` or null.
  - **`meet_nearby(p_band, p_limit)`** returns small cards (`profile_id`, `first_name`, `age`,
    `verified`, `photo {photo_id, thumb_path}`, `distance_band`, `area_label`, `active`), nearest
    band first and then by activity, people active in the last seven days only. Each call returns
    people not yet shown today, so keep earlier pages; at `meet.nearby.max_per_day` the only row is
    `{refreshes_at}`. A band that is not one of the labels is `ERR_INVALID_ARGUMENT`. Needs
    `meet.nearby`.
  - **`meet_get_profile(p_profile_id)`** returns the full card and counts a view (a number, never
    the viewer). Blocked either way, paused, held, suspended, unmatched, far, oneself or missing
    are all `ERR_MEET_PROFILE_NOT_FOUND`: there is no oracle.
  - **`meet_swipe(key, profile_id, 'like'|'pass', 'like'|'super_interest', 0)`** returns
    `{matched, match_id, conversation_id, expires_at, wallet}`, as in
    `fixtures/meet/expiring-match.json`. **`conversation_id` is null until M1-PR6** builds
    conversations, and `wallet` is null until M2. The target must be in today's set or Nearby
    list, or have sent the caller a super interest or (in the last week) a wink, else
    `ERR_MEET_PROFILE_NOT_FOUND`. `p_expected_cost` must be 0 (`ERR_INVALID_ARGUMENT`): nothing
    costs anything in M1. Limits: `meet.limits.likes_per_day` likes and
    `meet.limits.super_interest_free_per_day` super interest (`ERR_MEET_DAILY_LIMIT`); a like
    while a `likes` restriction runs is `ERR_MEET_RESTRICTED`, a pass never is. A pass hides the
    person for `meet.discovery.pass_cooldown_days`. Two people liking each other make one pending
    match with `meet.match.ttl_hours` to say hello, and both get a `meet_match` notification
    (`/meet/matches/<id>`).
  - **`meet_send_signal(key, profile_id, 'wink'|'poke', 0)`** returns `{remaining, wallet}`. A
    wink goes to anybody the caller may view, a poke to a match; one of each per person per day
    (a repeat is answered and not counted); limits as for likes, and a `likes` restriction holds
    both back.
  - **`meet_likes_summary()`** returns `{likes_count, super_interests[], winks[], views_today}`
    (small cards; the people who liked the caller are counted, never named, until M2's reveal).
    Reading it marks the likes seen, which clears `meet_get_state().unread.likes`.
  - **`meet_matches()`** lists live matches, waiting ones first (soonest to end first); a pending
    match past its `expires_at` is gone even before the five-minute sweep expires it. Draw the
    timer from `expires_at`; once `engaged` is true it is history.
  - **`meet_unmatch(key, match_id)`** is permanent: neither person is shown the other again,
    anywhere. It is a way out, so it works while suspended or shut out. A match that is not live
    is `ERR_MEET_MATCH_NOT_FOUND`.
  - **`meet_get_state().unread`** now carries `likes` (unseen, unanswered) and `matches` (waiting
    for a first message); `chats` arrives with M1-PR6.
  - A block (either way, including `meet_report` with `p_block` and an errands `block_user`)
    closes the pair's match as `closed_block`; a suspension or ban closes the person's matches as `closed_moderation`; an
    unblock or a lifted suspension restores nothing (`state-machines/meet_match.json`).
- **Notifications**: the Meet kinds are in use: `meet_like` (likes, super interest, winks and
  pokes, coalesced per person for three hours), `meet_match` and `meet_reminder` (once,
  `meet.match.reminder_hours_before` before a waiting match ends). Title keys:
  `notification.meet.like.title`, `notification.meet.super_interest.title`,
  `notification.meet.wink.title`, `notification.meet.poke.title`,
  `notification.meet.match.title`, `notification.meet.match_reminder.title`, each with a
  `.body`. Params are ids only (`match_id`, and `coalesce`, which the app ignores). A Meet push
  goes only to devices registered on `meet.min_client_version` (never below 1.5.0), so register
  `app_version` with the device. More than `meet.notify.max_social_per_hour` social
  notifications in an hour still reach the inbox, without a push.
- **`notification_preferences.category`** accepts `social` (likes, matches, messages; M2 gifts
  and requests; M3 calls) and `social_nudges` (reminders; M2 progress) beside `transactional` and
  `marketing`. A Meet category with no row of its own follows the channel's `transactional` row
  (its switch and quiet hours), so somebody who turned push off gets no Meet push either; with
  neither row, push is on. Quiet hours apply to every Meet kind.
- **Tables, all functions-only**: `meet_daily_sets`, `meet_swipes`, `meet_signals`,
  `meet_daily_counters`, `meet_matches` and `meet_profile_view_counts`. None is in
  `db-types/tables.json`.
- **Errors**: `ERR_MEET_RESTRICTED`, `ERR_MEET_DAILY_LIMIT` and `ERR_MEET_MATCH_NOT_FOUND` move
  from planned to implemented.
- **Private 1:1 chat built** (`20261126120500_meet_v5_chat`, M1-PR6). Five stubs now have bodies,
  with the signatures, return shapes and grants unchanged, and lose `not_built`:
  `meet_conversations`, `meet_messages`, `meet_send_message`, `meet_mark_read` and
  `meet_react_to_message`. All need `meet.chat`. What to build against:
  - **A match opens a conversation**: `meet_swipe`'s result and `meet_matches()` now carry a real
    `conversation_id` (one per pair; a later match between the same two reopens it, empty). Route a
    new match straight to the chat.
  - **`meet_send_message(key, conversation_id, body, 'text'|'emoji')`** returns
    `{status: 'sent'|'blocked', message_id, reason, restricted_until}`, exactly as
    `fixtures/meet/blocked-message.json` draws it. **A block is a status, never an error**: show the
    banner for `reason` (`contact`, `solicitation`, `scam`, `sexual`, `underage`, `harassment`, or
    `not_allowed` when the errands rules refuse it), keep the draft, draw no bubble. The third strike
    in a day answers with `restricted_until`; after that a send is `ERR_MEET_RESTRICTED` until it
    ends. `reason: 'platform'` on a `sent` message means "show the keep-it-in-Meet tip". A held
    message is delivered and looks like any other to its sender. Text only (D4: no images, voice
    notes or links in Meet chat): at most 1,000 characters, and an `emoji` message holds no letters
    or digits; `kind` is `text` or `emoji` (`ERR_INVALID_ARGUMENT` otherwise). The first message in a
    conversation engages the match (its timer is history; `meet_matches().engaged` turns true).
    Other refusals, all raised before anything is recorded: `ERR_MEET_CONVERSATION_NOT_FOUND` (not a
    member), `ERR_MEET_CONVERSATION_CLOSED` (closed, a waiting match past `expires_at`, or the two
    no longer reachable in either direction, a hold on the sender included; no reason),
    `ERR_MEET_RATE_LIMITED`
    (`meet.limits.messages_per_minute`, refused sends included) and `ERR_MEET_DAILY_LIMIT`
    (`meet.limits.new_conversations_per_day`: a first message in a conversation). Digits split across
    a sender's messages are joined for `meet.contact_filter.tail_window_minutes`.
  - **`meet_conversations(p_before, p_limit)`** lists open conversations whose other member is still
    reachable, most recent first: `{conversation_id, profile (small card), status, origin,
    last_message {id, from_me, kind, preview (at most 80 characters; null when removed), at} | null,
    unread, match_expires_at (only while the match waits for a first message)}`. Page with the last
    row's `last_message.at` (or its opening time when it has no message).
  - **`meet_messages(conversation_id, p_before_id, p_limit)`** returns messages newest first:
    `{id, from_me, kind, body, payload, reactions [{emoji, from_me}], created_at, removed,
    peer_last_read_id}`. A removed message keeps its place with `removed: true` and no body.
    `peer_last_read_id` is null unless the other member has read receipts on. A closed conversation
    stays readable until its purge (`meet.retention.closed_conversation_days`), unless the other
    member is hidden (a block or an unmatch makes it `ERR_MEET_CONVERSATION_NOT_FOUND`). When the
    other member deletes their Meet profile the conversation closes (`meet.closed`) and stays
    readable, and its messages reportable, to the one left until the purge. Message ids are
    bigints: keep them opaque.
  - **`meet_mark_read(conversation_id, last_message_id)`** only ever moves forward and never past the
    conversation's last message; no key. It answers `ERR_MEET_CONVERSATION_NOT_FOUND` wherever
    `meet_messages` does. **`meet_react_to_message(key, conversation_id,
    message_id, emoji)`**: one of six free emoji (`U+2764 U+FE0F`, `U+1F602`, `U+1F525`, `U+1F62E`,
    `U+1F622`, `U+1F44D`), one per person per message; NULL removes it.
  - **`meet_get_state().unread.chats`** counts conversations with unread messages.
  - **Realtime**: subscribe to `meet:{conversation_id}` (private). The server sends `meet.message`
    `{conversation_id, message_id}`, `meet.read` `{profile_id, message_id}` (only while the reader
    shares receipts), `meet.reaction` `{message_id}` and `meet.closed` `{}`; refetch through the
    RPCs on each. Clients may send `meet.typing` `{profile_id}`
    (`realtime-events/client-events.json`). Only the two members may join, while the conversation
    is open, `meet.chat` is on for them and they can still reach each other. **Render nothing from a
    payload**: the server's carry ids only, but a member can broadcast on the topic with any payload,
    so treat every event as "refetch" (and `meet.typing` as "the other member is typing", whatever
    `profile_id` it names).
  - **Notifications**: `meet_message` (`notification.meet.message.title` / `.body`, params
    `{conversation_id}`, deep link `/meet/chats/<conversation_id>`), at most one per conversation
    in ten minutes, never while the recipient has muted the conversation, and subject to their push
    switch and quiet hours like every Meet kind.
- **Tables, all functions-only**: `meet_conversations`, `meet_conversation_members`, `meet_messages`
  (monthly partitions, cron `meet-messages-partitions`) and `meet_message_reactions`. None is in
  `db-types/tables.json`. `realtime-events/channels.json` gains `meet:{id}`.
- **Errors**: `ERR_MEET_CONVERSATION_NOT_FOUND` and `ERR_MEET_CONVERSATION_CLOSED` move from planned
  to implemented; `ERR_MEET_RESTRICTED`, `ERR_MEET_RATE_LIMITED` and `ERR_MEET_DAILY_LIMIT` now also
  cover messages and new conversations.
- **Statuses, games and the daily question built** (`20261126120600_meet_v5_statuses_games`,
  M1-PR7). Eleven stubs now have bodies, with the signatures, return shapes and grants unchanged,
  and lose `not_built`. **No money**: nothing here costs anything (`p_expected_cost` must be 0, and
  `cost` in the catalogue is 0). What to build against:
  - **`meet_post_status(key, 'text', body, background_key 'g1'..'g8', NULL, NULL, audience)`** (needs
    `meet.statuses` and an active profile) returns `{status_id, state}`: `live`, or `pending_review`
    when the text is held for a person (shown to nobody meanwhile; the poster sees it waiting).
    `audience` is `matches` (the default) or `matches_and_admirers` (people who liked the poster and
    whom the poster has not passed); there is no wider audience (D13). Text is screened like a bio:
    `ERR_MEET_CONTACT_NOT_ALLOWED` / `ERR_MEET_SOLICITATION_NOT_ALLOWED` / `ERR_CONTENT_NOT_ALLOWED`
    write nothing and record no strike. Three a day (`meet.status.max_per_day`,
    `ERR_MEET_STATUS_LIMIT`; deleting one does not give it back), 24 hours each, held back by a
    `statuses` restriction (`ERR_MEET_RESTRICTED`) and by `ERR_MEET_CARD_REQUIRED` only if an
    operator raises `meet.status.post_min_card`. **Text only in M1** (OD-48): `kind 'photo'` answers
    `ERR_MEET_VERIFICATION_REQUIRED`, and `ERR_FEATURE_UNAVAILABLE` for a verified profile until
    M1-PR9 builds verification and the photo review; hide the photo option.
  - **`meet_status_ring()`** returns `{profile (small card), is_me, statuses[]}` rows: the caller's
    own first (each status with `state`, `audience` and `view_count`), then everybody whose live
    status the caller may see, unseen before seen; each status `{id, kind, body, background_key,
    media_path, thumb_path, expires_at, seen}`. **`meet_view_status(id)`** (no key, idempotent)
    marks one seen; **`meet_status_viewers(id)`** (the poster only) lists by name only the viewers
    the poster already knows (a live match or a super-interest sender) as small cards plus
    `viewed_at`; every other viewer is in `view_count` alone. Show "seen by N" from the count and
    never imply the list is everybody. **`meet_delete_status(key, id)`** takes one's own down at once
    (also while suspended). Anything not visible is `ERR_MEET_STATUS_NOT_FOUND`.
  - **`meet_game_catalogue()`** lists `this_or_that`, `compatibility_quiz` and
    `light_truth_or_dare` with `available`, `locked_reason` (`daily_limit`; `card_required` from M2),
    `free_rounds_left` (`meet.games.free_rounds_per_day`, 5) and `cost` 0. **`meet_start_game(key,
    conversation_id, game_key, 0)`** (needs `meet.games` and `meet.chat`) returns `{round_id,
    game_key, prompt, options, message_id}` and posts a `game` message whose `payload` is
    `{round_id}`; render that message as the round's card. Refusals: as `meet_send_message`
    (`ERR_MEET_CONVERSATION_NOT_FOUND`, `ERR_MEET_CONVERSATION_CLOSED`, `ERR_MEET_RESTRICTED` for a
    `messages` restriction), plus `ERR_MEET_DAILY_LIMIT` and `ERR_MEET_CARD_REQUIRED`. A round does
    not engage a match: only a message does.
  - **`meet_answer_game(key, round_id, answer)`**: `{"choice": n}` for a round with options,
    `{"text": "..."}` (1 to 150 characters, screened like profile text) for a truth or dare. Returns
    `{state: 'waiting'|'revealed', answers}`; `answers` is null until **both** have answered, then
    `[{from_me, choice, label, text, withheld}]`. `withheld: true` means the other member's text is
    not shown (it is under review, or was removed); show "answered" without the text. One answer
    each (`ERR_MEET_ROUND_CLOSED` for a second, a revealed or expired round, a closed
    conversation, or a match no longer live); `ERR_MEET_ROUND_NOT_FOUND` for anybody else. An answer
    passes a message's gates: `ERR_FEATURE_UNAVAILABLE` with Meet chat off for the caller, and
    `ERR_MEET_RESTRICTED` for a free-text answer under a `messages` restriction (a choice is not
    held back). `meet_answer_daily_question` answers a second, simultaneous call with the same
    `ERR_INVALID_ARGUMENT` as a later one. **`meet_get_round(round_id)`**
    returns `{round_id, conversation_id, game_key, prompt, options, state, expires_at, started_by_me,
    my_answer, peer_answered, answers}`: `peer_answered` says the other member has answered, never
    what. Prompts and labels come in the reader's language (`profiles.language`: `pcm` or `en`), so
    the two members may read one round in two languages; options line up by index. Realtime:
    `meet.game` `{round_id}` on `meet:{conversation_id}`; refetch with `meet_get_round`.
  - **`meet_daily_question()`** (needs `meet.games`, no active profile) returns `{day, prompt,
    options, my_answer {choice, label} | null, match_answers [{profile, choice, label}]}`, or null
    when there is nothing to ask. `match_answers` is empty until the caller has answered.
    **`meet_answer_daily_question(key, {"choice": n})`** answers once (`ERR_INVALID_ARGUMENT` for a
    second). The full card's **`daily_answer`** (`meet_daily_set`, `meet_get_profile`) is now
    `{prompt, answer}` once the caller has answered today's question and the person has too, as
    `fixtures/meet/daily-set.json` draws it; null otherwise.
  - **Reports**: `meet_report` takes `meet_status` (from somebody in its audience, while it is live)
    and `meet_game_answer` (the other member's free-text answer, once revealed); both open or join a
    case, and upheld takes the content down.
- **Tables, all functions-only**: `meet_statuses`, `meet_status_views`, `meet_games`,
  `meet_game_prompts` (curated en and pcm prompts, every one `[A]`, OD-50), `meet_game_rounds`,
  `meet_game_answers`, `meet_daily_questions`, `meet_daily_question_answers`;
  `meet_daily_counters` gains `statuses_posted` and `game_rounds`. None is in
  `db-types/tables.json`. `realtime-events/channels.json` gains `meet.game` on `meet:{id}`.
- **Errors**: `ERR_MEET_STATUS_NOT_FOUND`, `ERR_MEET_STATUS_LIMIT`, `ERR_MEET_VERIFICATION_REQUIRED`,
  `ERR_MEET_CARD_REQUIRED`, `ERR_MEET_ROUND_NOT_FOUND` and `ERR_MEET_ROUND_CLOSED` move from planned
  to implemented.
- **The underage hold rules** (§8.1 L4) now also cover statuses and free-text game answers; a held
  one opens its case at child-safety priority. `[A]`, OD-50.
- **Export, erasure and retention for Meet** (`20261126120700_meet_v5_lifecycle`, M1-PR8). Nothing
  an app calls changed shape; the data export a person requests (`request_data_export`) now
  carries a `meet` section. What to know:
  - **The export is own data only**: eligibility (with the person's own birth date), profile,
    photos, prompts, discovery preferences **without "show me"** (§8.7: the owner reads it in the
    app, `meet_get_my_profile().prefs`, and it is never in any file), the likes, winks and reports
    they made, matches, conversations with **only their own messages**, reactions, statuses with
    a view count, rounds they started, their game and daily-question answers, counters, profile
    view counts, Meet blocks (by profile id, never an auth uid), restrictions, suspensions and the
    strikes they were told about. Never the other member's text, a like or report about them, a
    discovery hold, a held flag, a report's outcome, the filter's rule keys or the daily sets.
  - **Erasure** closes each open conversation as `erased` for both members (the other member reads
    it until `meet.retention.closed_conversation_days`, then `meet-daily` purges it, members'
    rows and rounds included) and also removes the person's counters, restrictions and strikes. An
    under-18 refusal, suspensions with their phone bars, and Meet blocks stay.
  - **Reports survive an erasure, pseudonymised**: the erased reporter's ids go (an open report
    with no subject keeps the uid that scopes it) and, once closed, their words; an erased subject's
    first name leaves every evidence snapshot, and their uid leaves closed reports (an open one
    keeps it so a moderator can still bar their phones). Evidence is kept until `retain_until`
    (closure + `evidence_after_close_days`, 90) and then purged with its copied photos; a decided
    Meet case's text snapshot goes on the same clock. A console reading `admin_meet_report_detail`
    gets `evidence.snapshot: null` once evidence is purged, and `first_name: null` with
    `pseudonymised: true` for an erased subject. A report still open at the erasure is
    pseudonymised the same way by `meet-daily` once it closes.
  - **The export never tells the person what Meet does not**: a match the other member closed
    reads `status: "closed"` (never `closed_block`, `closed_moderation` or their `unmatched`; §8.8,
    a block is never shown to the blocked person), a restriction carries no `source`, and a
    suspension for `child_safety` or `underage` reads `reason_code: "other"` (OD-49).
  - **`meet-daily` also purges** expired under-18 refusal devices and ended phone bars, and
    restrictions that ended more than `meet.retention.safety_event_months` ago `[A]`.
- **Photo verification and photo statuses** (`20261126120800_meet_v5_verification`, M1-PR9). The
  last five M1 stubs get their bodies, signatures and grants unchanged, and lose `not_built`; no
  Meet function is a stub any more. What to build against:
  - **`meet_verification_pose(key)`** (needs `meet.photo_verification` and a Meet profile) returns
    `{verification_id, pose_key, expires_at, status: 'issued'}`: show the pose
    (`two_fingers_left`, `thumb_up`, `hand_on_chin`, `touch_ear`, `wave_right`, `point_up`) and take
    one JPEG selfie within ten minutes. While an attempt waits for a person it returns that one,
    `{verification_id, pose_key, expires_at: null, status: 'submitted'}`: show "in review". Five a
    day (`ERR_MEET_RATE_LIMITED`); asking again lapses the previous unanswered pose.
  - **Upload** the selfie to `meet-verify/<auth uid>/<verification_id>.jpg`. The bucket now admits
    only that name, for an issued pose that has not expired; nothing reads it back.
  - **`meet_submit_verification(key, verification_id, selfie_path)`** returns
    `{verification_id, status: 'submitted'}`. Call `record_consent('biometric', true, ...)` first
    (the VerifyPage's consent step): without it `ERR_CONSENT_REQUIRED`. A lapsed or foreign
    attempt, or a second attempt while one is already in review, is
    `ERR_MEET_VERIFICATION_NOT_FOUND` (now `implemented`); no file is
    `ERR_UPLOAD_NOT_FOUND`. Every refusal writes nothing.
  - The person hears the outcome as a `meet_account` notification, title
    `notification.meet.verification.title`, body `notification.meet.verification.approved` or
    `.rejected` (never the reason), linking `/meet/me/verify`. Approval sets the profile's
    `verified` (the blue tick every card already draws). The selfie is deleted 30 days after the
    decision ("Deleted 30 days after review").
  - **Console** (verification officer and meet moderator in country scope, super admin; aal2):
    `admin_meet_verification_queue(p_limit)` returns jsonb rows `{verification_id, profile_id,
    first_name, country_code, pose_key, submitted_at, already_verified, attempts_30d,
    photos[{photo_id, position, status, media_path, thumb_path}]}`, oldest first, never the
    caller's own and never the selfie's path. A verification officer may sign those `meet-media`
    photos while the attempt waits. Open the selfie with `kyc-document-url`
    `{subject: 'meet_verification', verification_id, reason_code}` (300 s, `no-store`; a stale
    code is `401 ERR_REAUTH_REQUIRED`). `admin_meet_decide_verification(key, id, approve,
    reason_code)` takes no reason to approve and one of `pose_mismatch`, `not_same_person`,
    `not_clear`, `no_face`, `underage_appearance`, `other` to reject, needs a fresh TOTP code,
    refuses the caller's own attempt (`ERR_PERMISSION_DENIED`) and a decided one
    (`ERR_ILLEGAL_TRANSITION`), and returns `{verification_id, status}`. `underage_appearance`
    holds the profile from discovery and opens a priority-1 child-safety report. A rejection as
    `not_same_person` or `underage_appearance` also withdraws a tick the profile already had (its
    card stops showing `verified`); the other four reasons leave it.
  - **Photo statuses** (D13, OD-41): `meet_post_status(key, 'photo', caption or NULL, NULL,
    inbox_path, thumb_inbox_path, audience)` from a photo-verified profile, with both files
    uploaded to `meet-inbox/<auth uid>/<uuid>.<jpg|png|webp>` as for a profile photo, returns
    `{status_id, state: 'processing'}`. It becomes `pending_review` once stored and `live` when a
    person clears it (the poster is told either way); a photo the worker cannot use takes the
    status down (`removed`). Its files are `media_path` and `thumb_path` under
    `meet-media/<profile_id>/s/`, fetched through the authenticated endpoint like any Meet photo:
    the poster and staff while it waits, its audience only once live. The 24 hours run from
    posting. Show the photo option to verified profiles; `ERR_UPLOAD_NOT_FOUND` means an inbox file
    is missing.
### Changed
- **`private.may_join_topic`** gains the `meet:{conversation_id}` branch. Every topic that existed
  before (`user`, `request:*:customer`, `request:*:provider:*`, `job:*`, `ops:sos`) answers exactly
  as it did; 1.4.0 subscribes to nothing new.
- **`meet_report` with `meet_message`**: a member may report the other member's message (anybody
  else naming its id gets `ERR_MEET_PROFILE_NOT_FOUND`); the evidence holds the message and up to
  ten messages before it, and a case opens (or the open one is joined) so a moderator can take it
  down. Upheld, the message reads as `removed` to both members.
- **`notifications-worker` asks for push targets by kind** (`dispatch_push_targets_for_kind`,
  service role only). For `meet_*` kinds it also refuses a device whose integrity verdict, where
  `device-integrity` writes it (`status`), is `fail`. Errands pushes keep exactly the filter
  `dispatch_push_targets` had (a `verdict` key nothing writes) and so reach the same devices as
  before; whether they should honour the real verdict is an owner decision, not part of Meet. `FORBIDDEN_IN_PUSH` gains `cowries`, `units`,
  `first_name` and `gift_key`.
- **`meet_moderator` is refused by every "any admin" read**: the `countries`, `feature_flags`,
  `remote_config` and `config_changes` policies and `config_change_queue`, `country_pack_readiness`,
  `admin_overview`, `kpi_jobs_by_state`, `kpi_funnel` and `kpi_supply_demand`, which admitted every
  value of `admin_role` and now name the five that existed before. Nothing changed for those five.
  The catalogue now lists those five under `requires.admin_roles` for `admin_overview` (which had
  shown only the super admin and finance roles its money columns test), `config_change_queue` and
  `country_pack_readiness`. A console must not offer the dashboard, config pages or the admin
  assistant to an account whose only role is `meet_moderator`.
- **`public.blocks` gains `source`** (`errands` by default, or `meet`), and its read policy shows a
  blocker only their errands blocks: a Meet block's `blocked_id` is the auth uid behind an opaque
  Meet profile (D15). Support reads errands blocks in scope as before; Meet blocks are read by a
  meet moderator in scope and a super admin. `is_blocked_pair` is unchanged, so a Meet block
  hides two people from each other in errands too (OD-52). 1.4.0 reads its own errands blocks
  exactly as before.
- **`moderation_cases`** gains six `meet_*` subject kinds. Its read policy splits on the kind: an
  errands case reads as before; a Meet case is read by a meet moderator in scope and a super
  admin, **never by its author** (that would tell them they were reported; staff with a Meet
  profile included) and never by support. A Meet block is not shown to a moderator it blocks.
  `moderation_queue()` leaves Meet cases out, and `decide_moderation_case()` answers
  `ERR_MODERATION_CASE_NOT_FOUND` for one. Errands cases behave exactly as before.
- **`approvals`**: a `meet_ban` row is read by a meet moderator in scope and a super admin, not by
  a finance officer; every other kind reads as before.
- **`record_consent` refuses `meet_terms` and `meet_sensitive_data`**, granted or withdrawn, with
  `ERR_INVALID_ARGUMENT` (an error it already raised). Only the Meet RPCs record them: `meet_terms`
  stands for a passed 18+ check, so a client must not be able to write one for itself. Every other
  kind behaves as before, and no app passes either value.
- **Switching `meet.v5`, `meet.purchases` or `meet.vip` on is checked by the database** (design
  D23): `meet.v5` on beyond testers-only before every m1 item is done, and `meet.purchases` /
  `meet.vip` on at all before the m2_testers items (testers-only) or the m2 items (general) are
  done, is refused with `ERR_MEET_NOT_READY` on every write path, a `review_config_change` apply
  included (the proposal stays pending, its signature unspent). What is checked is a widening: a
  change to a flag that is already on and admits nobody new (a lower rollout, back to
  testers-only, `client_visible`) is never refused, so the rollout stays a brake while an item has
  lapsed. Switching any flag off is never refused.
- **`private.collect_personal_data` and `private.erase_account`** are restated whole, one line
  each: the export carries `meet_tester` (`{tester, added_at}`, or null; the staff note is not
  exported) and an erasure deletes the tester row. Service role only; nothing an app calls.
- **`rpc-catalog/index.json`** entries may carry `"not_built": true` (generator), and a stub lists
  `ERR_FEATURE_UNAVAILABLE` among its errors.
- **`ERR_FEATURE_UNAVAILABLE` from `meet_get_state`** (M1-PR3): it no longer raises; Meet off is
  `{v5: false}`. Any other Meet function still raises it when Meet is off for the caller.
- **`private.meet_require_access`** (M1-PR3) is restated whole: after the flag and the country it
  refuses an account refused as under 18, a barred device (`ERR_MEET_UNAVAILABLE`), no check-in
  (`ERR_MEET_ELIGIBILITY_REQUIRED`), an outdated guidelines acceptance
  (`ERR_MEET_GUIDELINES_OUTDATED`) and, where needed, a profile that is not active
  (`ERR_MEET_PROFILE_INCOMPLETE`). The suspension check arrives with M1-PR4.
- **`private.invoke_edge_worker`** (M1-PR3) adds `meet-media-worker` to its list. Service side only.
- **`private.erase_account`** (M1-PR3) is restated again, from M1-PR2's version: an erasure now
  removes the Meet profile, its photos, prompts, "show me" and stored files, and an adult's
  eligibility row with the birth date; a refusal's row (no date) stays. Service role only.
- **`private.collect_personal_data`** and **`private.erase_account`** (M1-PR8) are restated again,
  from M1-PR2's and M1-PR3's versions: the export gains `meet` (`private.meet_collect_personal_data`)
  and the erasure's Meet lines become one call to `private.meet_erase_account`. Service role only.
- **`storage-worker`** gains `storage.erase_evidence` `{bucket: 'meet-media', report_id}` on the
  subject profile's folder: it removes `<profile_id>/e/<report_id>/` and nothing else, and only
  `meet-daily`'s retention purge emits it (`storage.erase_object` still refuses every `e/` path).
- **`private.meet_upload_allowed`**, **`private.meet_sweep_inbox`**, **`private.meet_media_failed`**,
  **`private.meet_media_ingested`**, **`private.meet_media_visible_to`**, **`public.meet_post_status`**,
  **`private.meet_collect_personal_data`** and **`private.meet_erase_account`** (M1-PR9) are restated
  from their latest definitions for verification and photo statuses (above); the export gains
  `meet.verifications` (no reviewer, an under-18 rejection reads `other`), and an erasure deletes
  the attempts and their selfies unless an open under-18 or child-safety report holds the person.
- **`meet-media-worker`** ingests `kind: 'status'` events (`thumb_id` in the payload) to
  `<profile_id>/s/`. **`kyc-document-url`** gains `subject: 'meet_verification'` (OpenAPI updated);
  a body without `subject`, or with `subject: 'kyc_document'`, behaves as before. A new daily cron,
  `meet-verify-purge` (02:20), erases selfies through `storage.erase_object` on `meet-verify`.

**PATCH**: Meet v5 M0, authored ahead of the build (ADR-0026, ADR-0027, ADR-0028). Nothing an app
can call changed: no function, table, enum value or error code was added.

### Added
- **`state-machines/meet_match.json`**: a match is `pending` for `meet.match.ttl_hours` (24), becomes
  `active` on the first delivered message, and otherwise ends `expired`, `unmatched`, `closed_block`
  or `closed_moderation`.
- **`state-machines/meet_play_purchase.json`**: a Play purchase token goes `received` → `pending` →
  `verified` → `granted` → `completed`, or `rejected`, and a void takes it to `voided` or
  `partially_voided`. Server-side only; apps see the `meet-purchase-verify` result.
- **`fixtures/meet/`**: the daily set, a locked teaser, a blocked message, an expiring match, a held
  photo, a negative Cowrie balance and a pending purchase, plus `contact_filter_cases.json`, the 349
  vectors and 7 sequences that pgTAP 75 and both mock ports will run.

**PATCH**: `enums.json` and `db-types/tables.json` regenerated (Meet v5 M0); the values already
existed. Nothing in the database changed.

### Fixed
- **`notification_kind`** now lists `call_incoming` and `call_missed`, after `system`, which is
  where `20260921120400_notification_kinds_for_calls` put them and what 1.0.0-preview.4 announced.
  The generator did not replay `ALTER TYPE ... ADD VALUE`, so both files had described the enum as
  it was before that migration. The same list appears on `notifications.kind`. No other artefact
  changed: no client-callable function takes or returns this enum.

**MINOR**: direct payment (ADR-0025, `20261121120000_direct_payment_mode`). Additive: nothing an app
reads today changed shape, and a country without `payment_mode` behaves exactly as before.

### Added
- **`country_pack.client.payment_mode`** in `get_bootstrap()`: `in_app` (also what absence means) or
  `direct`. In `direct`, show **Confirm hire** instead of Pay, and hide tips, promo codes, disputes,
  the wallet and withdrawals. Nigeria is `direct` from this migration.
- **`country_pack.client.sign_in_methods`**: some of `phone`, `email`, `google`, `apple`. Absent
  means every method the app has. Nigeria is `["email", "google"]`: hide phone sign-in.
- **`confirm_hire(p_idempotency_key, p_request_id)`** → `assigned`. Customer only, from `agreed`, in
  a direct country; nothing is charged. Transition 32.
- **`record_goods_receipt(p_idempotency_key, p_request_id, p_spent_minor, p_storage_path)`** →
  `{spent_minor, cap_minor, agreed_minor, total_due_minor, currency}`. Provider or worker, while
  `in_progress`, on a direct job whose request has `item_float_minor` (the goods cap). `0` needs no
  receipt; anything else needs a path under `job-proofs/<request_id>/`. Until it is called,
  `completed_by_provider` refuses with `ERR_PROOF_REQUIRED` (detail `goods_receipt`). The customer
  is notified with `notifGoodsReceiptTitle` / `notifGoodsReceiptBody`.
- **`jobs.direct_payment`**, **`goods_spent_minor`**, **`goods_receipt_path`**, **`goods_recorded_at`**.
- Transition 33: a confirmed direct job closes after `chat_window_hours_after_confirm`.
- Errors **`ERR_DIRECT_PAYMENT_ONLY`** (a payment, tip, float top-up or dispute in a direct country or
  on a direct job), **`ERR_PAYMENT_REQUIRED`** (`confirm_hire` in an in-app country) and
  **`ERR_GOODS_OVER_CAP`**.

### Changed
- `cancel_job` on a direct job returns `refund_minor = 0, fee_minor = 0`, and refuses from
  `completed_by_provider` on.

**MINOR**: first-run role selection, the service catalogue as data, and Ask Suskii usage control
(20261103120000–120200). Additive for every app: no column, function or field an app reads today
changed shape or meaning.

### Added
- **`select_initial_role(p_role, p_idempotency_key)`** → `{role_selected, signup_role, active_mode,
  provider_status}`. Answered once; a later answer changes nothing. Choosing `provider` does **not**
  enter provider mode: `set_active_mode('provider')` still needs an approved provider.
- **`get_bootstrap().user`**: `role_selected` (false only for accounts created after this migration
  that have not answered), `signup_role`, and `provider_status`, one of `not_registered`,
  `pending_verification`, `pending_approval`, `approved`, `rejected`, `suspended`.
- **`service_categories.display_names`** and **`descriptions`**: language code → text, English always
  present. A service an admin adds has `name_key = 'svc_<key>'`, which no app translates: show the
  stored name. The 21 existing services keep their keys, ids and `name_key`s.
- `service_categories` rows are now readable when inactive, so a past request keeps its service's
  name. **Pickers must keep asking for `active = true`**, as both apps already do.
- Staff: `admin_save_service`, `admin_set_service_active`, `admin_service_catalogue` (super admin to
  change, support and verification to read). There is no delete.
- **`my_ai_usage()`** → the caller's allowance: `daily_limit`, `used_today`, `remaining_today`,
  `monthly_limit`, `used_this_month`, `remaining_this_month`, `credits`, `suspended_until`,
  `day_resets_at`, `month_resets_at`, `available`.
- **`POST /concierge`** responses gain `limited`, `reset_at` and `usage`, and may return `409
  ERR_IDEMPOTENCY_IN_PROGRESS` when the same key is already being answered.
- `concierge_release_turn` (called by the function, not the app) and `concierge_record_turn`'s new
  trailing `p_location`.
- Staff: `admin_ai_usage_summary`, `admin_ai_users`, `admin_set_ai_quota`, `admin_grant_ai_credits`,
  `admin_set_ai_suspension`, `admin_set_ai_budget`, `admin_set_ai_tier`, `admin_set_ai_enabled`.

### Changed
- Ask Suskii's limits: 10 messages a day and 150 a month per person by default (was 200 a day), a
  3-second cooldown, and no halving for unverified customers. Counted from a reservation ledger, not
  from message rows, so simultaneous messages cannot get past them.

**MINOR**: in-app calls over LiveKit. Additive: one Edge Function, `POST /call-token`, the third an app
calls. `start_call`, `answer_call` and `end_call` are unchanged; the function runs the first two as the
caller and signs a token for the room `start_call` returns.

**MINOR**: Ask Suskii, the text concierge (ADR-0024). Additive: three RPCs, two readable tables, one
Edge Function, one error code.

### Added
- **`concierge_start(p_idempotency_key)`** → `{id, created_at, language}`. `ERR_FEATURE_UNAVAILABLE` when
  `concierge.text` is off for the caller's country, which makes the flag a server-side switch.
- **`concierge_begin_turn`** and **`concierge_record_turn`**: called by the `concierge` function as the
  customer. An app does not call them.
- **`POST /concierge`** (Edge Function): one turn. The second Edge Function an app calls.
- **`ai_conversations`** (`id, created_at, language, last_turn_at`) and **`ai_messages`** (`id,
  conversation_id, role, body, structured_draft, proposed_action, created_at`): own rows only, redacted
  as stored. Token counts and model ids are not granted.
- **`ERR_CONVERSATION_NOT_FOUND`**. `ERR_FEATURE_UNAVAILABLE` is now raised by the server, not only
  client-side.
- Realtime: `concierge.turn` on `user:{id}`, payload `{conversation_id}`.
- `ERR_NOTIFICATION_STALE` (internal): a notification's push was dropped because it reached the dispatcher more than `notifications.push_max_age_minutes` after it was raised. No client sees it; the inbox row still exists.
- `public.dispatch_clear_push_token(uuid)`, granted to `service_role` only, so it is not in the client RPC catalogue.
- `health?scope=safety` (Edge Function, monitoring key only): RB-06's SOS alarm, backed by `public.get_safety_alarm()` (`service_role` only). No app calls either.

### Fixed
- `health` in the OpenAPI: the status enum said `ok | degraded`, and the function has always returned `ok | warn | fail`; the 503 body is the snapshot, not the error envelope.

## [2.5.0] - 2026-10-24

Provider applicants can see their verification steps (audit 2026-10-24, AA.2). **MINOR**: an
optional argument.

### Changed

- **`get_my_kyc_profile(p_mode?)`**: optional `user_mode`, defaulting to the active mode as before.
  The provider verification screens send `provider` and the customer identity screen sends
  `customer`. Before this, an applicant was always in customer mode (`set_active_mode('provider')`
  refuses anyone unverified), so the screen drew the customer list and showed no provider steps,
  while `submit_kyc_for_review` checked the provider list. `overall_status` follows the same mode.

## [2.4.0] - 2026-10-24

The nearest providers first (ADR-0022). **MINOR**: one function added, and `rank_offers` gains a
column. That column is appended, so a client reading rows by name keeps working.

### Added

- **`nearby_providers(p_lat, p_lng, p_category_key?, p_radius_m?)`** returns one row
  `{total, radius_m, areas}`, where `areas` is a JSON array of `{lat, lng, providers}`:
  - ~1 km grid-cell centres (`nearby_providers_cell_deg`);
  - only cells with at least `nearby_providers_min_per_cell` (3) providers;
  - online, active providers in the caller's country, excluding blocked pairs;
  - never a provider's position.
- **`rank_offers` → `distance_km numeric`**: from the provider's last location in the past 30 minutes
  to the pickup, in 0.5 km steps, at least 0.5. NULL when either is unknown.
- **Remote config:** `matching_radius_ladder_m` (`[5000, 15000, 30000]`),
  `nearby_providers_min_per_cell` (3) and `nearby_providers_cell_deg` (0.01).
- **Reference data (seed):** the 36 states of Nigeria plus the FCT as `cities`. `akwa-ibom` and
  `cross-river` use hyphens, as the code check requires.

### Changed (behaviour, no signature change)

- **Matching** orders candidates in 500 m bands, then by score.
- **The fan-out** widens the radius along the ladder when nobody is in range.

## [2.3.0] - 2026-10-24

Suskii Meet, the country step for Google and Apple sign-ups, and customer verification switched off
by default (owner decisions; ADR-0020, ADR-0021). **MINOR**: functions added, one behaviour change
under an unchanged signature.

### Added

- **`set_initial_country(p_country_code, p_language?)`** → `char(2)`. Sets the caller's country
  once, while it is NULL (a `signInWithIdToken` sign-up has no metadata). The same answer again
  returns it; a different one raises `ERR_COUNTRY_ALREADY_SET`; a country that is not open raises
  `ERR_COUNTRY_NOT_SUPPORTED`.
- **Suskii Meet.**
  - `create_meetup(p_idempotency_key, p_title, p_description, p_topic, p_venue_name, p_venue_lat,
    p_venue_lng, p_starts_at, p_ends_at, p_capacity)` → `uuid`.
  - `list_meetups(p_lat?, p_lng?, p_radius_km?, p_topic?, p_limit?)`, `get_meetup(p_meetup_id)` and
    `my_meetups()`. Each returns rows `{id, title, description, topic, venue_name, venue_lat,
    venue_lng, starts_at, ends_at, capacity, attendee_count, status, host_first_name, is_host,
    is_attending, distance_km}`.
  - `join_meetup(p_idempotency_key, p_meetup_id)` → the number going.
  - `leave_meetup(p_meetup_id)` → `boolean`.
  - `cancel_meetup(p_idempotency_key, p_meetup_id)` → `meetup_status`.
  - `meetup_attendees(p_meetup_id)` → `{first_name, is_host, joined_at}`, for the host and the
    people going only.
  - Enums `meetup_topic` and `meetup_status`. No client table grants.
- **Error codes:** `ERR_COUNTRY_ALREADY_SET`, `ERR_COUNTRY_NOT_SET`, `ERR_MEETUP_NOT_FOUND`,
  `ERR_MEETUP_FULL`, `ERR_MEETUP_CLOSED`, `ERR_MEETUP_LIMIT_REACHED`, `ERR_MEETUP_TIME_INVALID`.
- **Remote config:**
  - `customer_verification_required` (client-visible, default `false`);
  - `meetup_max_active_hosted` (3).
- **Moderation:** `moderation_cases.subject_kind` admits `meetup`.

### Changed (behaviour, no signature change)

- **`publish_request`** (and the scheduled publisher) no longer requires
  `customer_verification = verified` unless `customer_verification_required` is `true` for the
  request's country. Providers are unaffected.

## [2.2.0] - 2026-10-13

The last provider tool, promo codes that can actually be redeemed, and invite-by-phone without the
account oracle (audit 2026-10-13, part 3). **MINOR**: one function added; the rest are behaviour
changes under the same signatures, and a client built against 2.1.0 keeps working (the app looks
an invitation up in the member list by the id the invite returned, and both now carry the same
opaque id).

### Added

- **`provider_demand_heatmap()`** → up to 50 cells `{cell_id, center_lat, center_lng,
  open_requests, intensity, label}`: open requests in the caller's country and categories, on a
  0.02-degree grid (`demand_heatmap_cell_deg`), each cell reporting its centre, never a pickup.
  Cells with fewer than `demand_heatmap_min_requests` (5, never below 2) are not returned.
  `intensity` is relative to the busiest cell. Active, verified providers only.

### Changed (behaviour, no signature change)

- **`invite_member_by_phone`** no longer raises `ERR_PROFILE_NOT_FOUND` and no longer returns the
  invitee's user id (Z.20). A number without an account becomes a pending invitation, kept as a
  blind index and the masked number, and claimed when that number signs up and opens
  `my_organization_invitations`. The return value is the invitation's id: a keyed hash, the same
  shape for both kinds, under which `my_organization_members` lists it.
- **`my_organization_members`** lists every invitation not yet accepted, with or without an account,
  as the same row: the masked number, `invited`, `pending`, no jobs, nothing earned, and the
  opaque id. A member's real id and name appear once they accept.
- **`my_organization.member_count`** includes pending invitations.
- **`remove_member`** takes an invitation's id as well as a member's.
- **`my_organization_invitations`** claims any pending invitation to the caller's number before
  answering, so it now writes (it was `STABLE`).

### Clients

- Both apps now send `start_payment`'s `p_promo_code` and preview it with `preview_promo` on the
  pay screen. Neither did before, so no promo code could ever be redeemed (Z.21).

## [2.1.0] - 2026-10-13

The admin console's backend (audit 2026-10-13 Z.8) and the four mobile repositories that drew
from mock data in every build (Z.9, Z.15). **MINOR**: everything is new or a behaviour that was
an unnamed failure before; no signature changes.

### Added: the admin console

- **`admin_overview()`**: one row per live country in the caller's scope: `active_users`,
  `active_jobs`, `offers_per_request` (numeric), `gmv_30d_minor`, `held_minor`,
  `open_disputes`, `open_sos`. Any admin. The two money columns are NULL unless the caller is
  `super_admin` or `finance_officer`.
- **`audit_search(p_before_id, p_limit, p_actor_id, p_action_prefix, p_target_id)`**:
  `super_admin` only, keyset-paged on `id`; `p_action_prefix` is `^[a-z0-9_.]{1,60}$`. The search
  is itself audited (`audit.search`).
- **`admin_staff_list()`** and **`admin_staff_lookup(p_email)`**: `super_admin` only. The
  lookup is an exact match, audited with the domain only, and raises `ERR_PROFILE_NOT_FOUND`
  when no account exists.
- **`dispute_resolution_quote(p_dispute_id, p_refund_bps)`**: what `resolve_dispute` will post
  for a refund share: `held_minor`, `refund_minor`, `commission_minor`, `gateway_fee_minor`,
  `provider_minor`, by the same arithmetic.
- **`admin_promo_codes(p_country)`**: full rows plus `uses`, for super admin, finance and
  support, scoped by country.
- `propose_config_change` takes two new targets, **`admin_user`** (roles, country scope, active)
  and **`promo_code`** (create, or change active/budget/end/limits), each needing one other
  super admin. Nobody may propose or sign a change to their own access.
- Edge Function **`kyc-document-url`** (`POST {upload_ref, reason_code}` →
  `{url, expires_at}`): a 60-second signed URL to a KYC document, issued only after
  `request_document_access` has written the access row as the officer. It is the second Edge
  Function an app calls, and the admin console is that app.

### Added: the business console and provider tools

- **`my_organization()`**, **`my_organization_members()`** (names for active members, a
  masked number for invited ones, `earnings_minor` for the owner only) and
  **`my_organization_invitations()`** (what the caller has been invited to, by name).
- **`invite_member_by_phone(p_idempotency_key, p_organization_id, p_phone_e164, p_role)`** →
  the invitee's id. Owner only; the person must already have an account under that number.
- **`assign_vehicle(p_idempotency_key, p_vehicle_id, p_worker_id)`**: owner or dispatcher;
  NULL unassigns.
- **`org_assignable_jobs()`** → request rows (with `service_categories` and `jobs`), funded and
  not yet handed to a worker. Owner or dispatcher.
- Table **`availability_schedules`** (own; the owner or dispatcher of an active member) and
  **`set_availability(p_idempotency_key, p_slots)`**, which replaces the week:
  `[{weekday 1-7, start_minutes, end_minutes ≤ 1440}]`.
- Table **`provider_earnings_goals`**, **`set_earnings_goal(p_idempotency_key, p_target_minor,
  p_period)`** (`weekly`/`monthly`) and **`my_earnings_goal()`** with progress computed in the
  provider's time zone.
- **`my_provider_insights(p_days default 30)`**: acceptance and completion rates, average rating
  and five-star share (numeric), response time; reviews still in their blind period are not
  counted.
- Error code **`ERR_ORGANIZATION_ALREADY_REGISTERED`**.

### Changed (behaviour, no signature change)

- **Step-up for the sensitive admin verbs (Z.11).** `approve_withdrawal`, `resolve_dispute`,
  `request_document_access`, `propose_config_change` and `review_config_change` now also need a
  TOTP code entered in the last five minutes, read from the JWT's `amr`
  (`{"method": "totp", "timestamp": …}`); `aal2` alone is refused with **`ERR_REAUTH_REQUIRED`**
  (new). Verify a fresh code on the same session (`mfa.challengeAndVerify`) and retry with the same
  idempotency key. `kyc-document-url` answers it as `401`. The catalogue marks these five with
  `requires.recent_mfa`.
- `register_organization` raises `ERR_ORGANIZATION_ALREADY_REGISTERED` for a registration number
  already on the platform in that country, where it failed on the UNIQUE constraint (`23505`).
- `analytics_report` honours the caller's country scope; a scoped caller asking for a view without
  `country_code` gets `ERR_PERMISSION_DENIED` (Z.12).
- Staff reads the RLS matrix specifies and the policies had left out (Z.14): support and dispute
  officers read `requests`, `offer_threads` and `offers`; finance, dispute and support read
  `payments`; finance and support read `payouts`, `withdrawals`, `promo_redemptions` and
  `referral_commissions`; finance, support and dispute read `tips`. All within country scope.

## [2.0.0] - 2026-10-12

Kimi's change requests, closed from the server side, and the two app data layers wired to them
in the same change. **MAJOR**: six signatures change (migration note in `HANDOFF.md`,
2026-10-13). No released client calls any of them correctly today: five took ciphertext no client
can produce, so both apps refused to call them, and the sixth (`create_trip_share`) is updated in
both apps here.

### Changed (breaking)

- **`create_trip_share` returns `jsonb`** `{share_id, token, url, expires_at}` instead of the bare
  token (CR-20260923-01). `url` is `remote_config.trip_share_base_url` + token, null until an
  environment sets the base (RB-08). A replay returns `share_id` and `expires_at` and never the
  token again.
- **Plaintext in, sealed server-side** (CR-20260923-06, -08, audit Y.19; ADR-0018). Each takes
  the value as typed, normalises it, seals it with its own data key bound to the row, and keeps a
  keyed blind index for the lookup that needs one:
  - `add_trusted_contact(p_idempotency_key, p_name, p_phone_e164, p_relationship_key)`; E.164,
    spaces and dashes allowed.
  - `submit_identity_document(p_idempotency_key, p_id_type, p_id_number)`; one identity per
    account is still enforced on the index, and the same person sending the same number again
    updates their one document.
  - `submit_police_clearance(p_idempotency_key, p_certificate_number, p_issued_on, p_expires_on,
    p_upload_ref, p_document_name)`; the upload must now be in the caller's own folder.
  - `register_organization(p_idempotency_key, p_legal_name, p_registration_number)`.
  - `register_vehicle(p_idempotency_key, p_type, p_plate, p_organization_id,
    p_assigned_worker_id, p_documents_expire_on)`.
  `add_payout_account` is unchanged: the payments worker opens its ciphertext under a KMS key, and
  its holder name must come from the gateway's name check.

### Added

- Display columns `trusted_contacts.phone_masked` (`+234••••••4567`),
  `organizations.registration_masked` and `vehicles.plate_masked`, readable wherever the row is.
- `submit_kyc_step` gains **`p_payload jsonb`** (CR-20260923-10 a) for `address` (`line1`, `city`,
  `state` required; `line2`, `landmark`), `guarantor` (`name`, `phone_e164`, `relationship`) and
  `credentials` (`description`). Unknown keys are refused; the payload is sealed. Existing
  three-argument calls are unchanged.
- **`get_kyc_step_payload(p_step_id, p_reason_code)` → `jsonb`**: verification officers in scope
  only, never their own, written to `audit.kyc_access` before it returns.
- **`submit_kyc_for_review(p_idempotency_key)` → `verification_status`** (CR-10 b): refuses with
  `ERR_KYC_INCOMPLETE` (now implemented; `DETAIL` lists the missing kinds) and decides nothing.
- `get_my_kyc_profile` rows gain `submitted_at`, `reviewed_at`, `overall_status` and
  `submitted_for_review_at` (CR-10 d).
- `provider_profiles.business_name`, client-updatable (CR-10 e).
- **`my_wallet_transactions(p_source, p_cursor, p_limit)`** and **`my_pending_balance(p_source,
  p_currency)`** (CR-20260923-03). Sources: `provider_earnings`, `referral_earnings`,
  `customer_wallet`. Amounts signed, money in positive.
- **`provider_home_summary()`** (CR-20260923-05, the home card).
- Remote config `trip_share_base_url` (not client-visible), null by default.

### Declined

- CR-10 (f): idempotency keys on `update_provider_services` / `update_provider_service_areas`.
  Both replace a set, so a retry converges on the same state.

## [1.5.0] - 2026-10-12

The item float top-up, for OD-04 as the client answered it on 2026-10-12: a receipt above the
float is never charged automatically; the provider asks and the customer approves in the app.
MINOR: one table, two functions and one payment kind, all new.

### Added

- **`public.float_top_ups`** (read by the customer and the job's provider or worker; staff by
  scope): `float_minor`, `spent_minor`, `amount_minor` (the difference), `status`
  (`requested` → `approved` → `paid`, or `declined` / `expired` / `cancelled` / `refunded`),
  `payment_id`, `respond_by`. One per job.
- **`request_float_top_up(p_idempotency_key, p_request_id, p_spent_minor, p_receipt_path)` →
  `uuid`**: the provider or dispatched worker, while the job is `in_progress` or
  `completed_by_provider`, with a receipt above the float. At most `float_top_up_max_bps` (100%)
  of the float above it.
- **`respond_float_top_up(p_idempotency_key, p_top_up_id, p_approve)` → `uuid`**: the customer,
  before `respond_by` (`float_top_up_response_hours`, 24). Approving returns a new payment to check
  out: the existing `get_payment_checkout(request_id)` returns its link, because it is the
  customer's latest payment on the job. Declining returns `NULL`.
- Payment kind **`float_top_up`**: the amount is the top-up plus the float fee surcharge
  (`item_float_fee_surcharge_bps`, 3%), and it moves no job state.
- Error codes `ERR_FLOAT_TOP_UP_EXISTS`, `ERR_FLOAT_TOP_UP_TOO_LARGE` and
  `ERR_FLOAT_TOP_UP_NOT_FOUND`.
- Remote config `float_top_up_max_bps` and `float_top_up_response_hours`, both client-visible.

### Changed (behaviour, no signature change)

- `submit_float_receipt` refuses a new receipt while a top-up is requested, approved or paid
  (`ERR_ILLEGAL_TRANSITION`); the receipt is the one the top-up was asked against.
- `approve_float_receipt` (and the auto-approval sweep) waits while a top-up is requested or
  approved, then releases the whole float including a paid top-up.
- When a top-up is declined, expires, or is approved and never paid, the job's receipt is set to
  the whole float, so the provider is reimbursed all of it. The difference is theirs to dispute.

## [1.4.0] - 2026-09-29

Saved places and access notes (RLS matrix §2; audit 2026-09-22c), on field-level encryption that
finally exists inside the database (ADR-0018). MINOR: one table and six functions, all new.

### Added

- **`public.saved_places`** (read own; update `label`, `point`, `landmark_note`). `label` has
  `requests.pickup_label`'s bounds (2–200), so a saved place fills a request's pickup or
  destination directly. `has_access_note` says whether a note exists; the ciphertext itself is
  granted to nobody. At most `remote_config.saved_places_max` (20, client-visible) per user.
- **`add_saved_place(p_idempotency_key, p_label, p_lat, p_lng, p_landmark_note?, p_access_note?)`
  → `uuid`**. The note is not part of the idempotency fingerprint, so a retry that differs only in
  the note replays the first result.
- **`set_saved_place_access_note(p_place_id, p_access_note)` → `boolean`** (blank clears),
  **`get_saved_place_access_note(p_place_id)` → `text`** (owner only),
  **`remove_saved_place(p_place_id)` → `boolean`**.
- **`set_request_access_note(p_request_id, p_access_note?, p_saved_place_id?)` → `boolean`**. The
  customer sets the note as text or copies it from one of their saved places (not both), from
  draft until the work is done. It can change while the provider travels.
- **`reveal_access_note(p_request_id)` → `text`**. It returns the note to the customer at any time,
  and to the assigned provider or dispatched worker **only while the job is `en_route`, `arrived`
  or `in_progress`** (`ERR_ILLEGAL_TRANSITION` before that). Everyone else gets
  `ERR_REQUEST_NOT_FOUND`. `NULL` means there is no note. Each provider read writes a `job_events`
  row with `reason_code = 'access_note_revealed'`, which the customer can see.
- Error codes `ERR_SAVED_PLACE_LIMIT` and `ERR_SAVED_PLACE_NOT_FOUND` (client), plus
  `ERR_ENCRYPTION_KEY_UNAVAILABLE` and `ERR_CIPHERTEXT_INVALID` (internal; RB-16).

### Behaviour worth knowing

- A request's note is **deleted** when the job leaves the working window: completion by the
  provider, cancellation, expiry or dispute. A provider screen that caches it must drop it on the
  same transition.
- The data export (`private.collect_personal_data`) now carries saved places, notes included.
  Erasure deletes them.

## [1.3.0] - 2026-09-28

### Added

- **`realtime-events/client-events.json`** — the first client-originated event: `provider.location`
  on `job:{id}`, the live position ADR-0009 has always specified and nothing had defined. The
  provider app sends it while a job is en route, arrived or in progress; the customer's map reads
  it. Authored, because `generate_v1.py` sees only `private.broadcast` calls. MINOR: nothing
  existing changes, and a client that ignores the event loses only the live map.

- **`storage-worker`** Edge Function (worker key only; no app calls it): removes the `avatars`
  folder of an erased account through the Storage API. `private.erase_account` now queues it on a
  new `storage` outbox aggregate (audit Y.30).

### Clarified

- Live tracking reads the broadcast, not `location_samples`: the RLS matrix gives participants the
  trail only after the job ends, so a client reading the table during a job saw nothing (audit
  2026-09-27 Y.31). The heartbeat (`heartbeat`, unchanged) is what writes the trail.

## [1.2.0] - 2026-09-27

The store-readiness audit (`docs/audit/AUDIT-2026-09-27.md`). Three functions, two tables, one
error code, and one server check tightened. MINOR: every change is additive for a client that
does not file proofs without uploading them, and the one that did was a bug (Y.5).

### Added

- **`request_account_deletion(p_idempotency_key text)` → `timestamptz`** — schedules erasure after
  `remote_config.account_deletion_grace_days` (30) and revokes every session. Asking again returns
  the same date. Closes **CR-20260923-07** (App Store 5.1.1(v), Play account-deletion policy).
- **`cancel_account_deletion(p_idempotency_key text)` → `boolean`** — true when a scheduled
  deletion was cancelled, false when there was none.
- **`request_data_export(p_idempotency_key text)` → `text`** — an `EXP-XXXXXXXXXX` reference. While
  a request is open, asking again returns the same reference.
- Tables `account_deletion_requests` and `data_export_requests` (own rows readable; support
  country-scoped) and enums `account_deletion_status`, `data_export_status`.
- `get_bootstrap().user.deletion_scheduled_for` (`timestamptz | null`), so the app can offer to keep
  the account on the first screen after signing back in.
- **`ERR_UPLOAD_NOT_FOUND`** (P0001, retryable).

### Changed

- **`submit_proof` refuses a path with no object in `job-proofs`** (`ERR_UPLOAD_NOT_FOUND`). Upload
  first, then file. Catalogue goes from 122 functions to 125.

## [1.1.0] - 2026-09-22

The fourth audit pass (`docs/audit/AUDIT-2026-09-22d.md`). One new function, one **breaking**
column grant, and two policies narrowed. MINOR rather than MAJOR because the breaking half is a
column nothing reads yet.

### Breaking, narrowly

- **`payments.checkout_url` is no longer granted to `authenticated`.** It is a capability -- whoever
  holds the URL can open the customer's hosted payment page -- and `private.is_job_participant`
  includes the provider, so a job's provider could read the customer's. The column is NULL today and
  stays NULL until a real gateway exists (client action 4), which is why this is a correction now
  rather than an incident later.

  **`select('*')` on `payments` will now fail.** Select explicit columns; `db-types/tables.json`
  lists the twenty that remain. Every other column is unchanged, including the whole amount
  breakdown, because a provider legitimately needs it to understand their own earnings.

### Added

- **`get_payment_checkout(p_request_id uuid)`** -> `(payment_id, checkout_url, status, expires_at)`.
  Answers the **payer only**, most recent payment first. This is where the checkout URL lives now.
  Catalogue goes from 121 functions to 122.

### Changed, and visible in the admin console

- **`profiles` is country-scoped for admins.** It read through `private.is_any_admin()`, so a
  support agent scoped to Nigeria read every profile on the platform. Now Support, Verification,
  Finance and Dispute are scoped and super admin is not, which is what the matrix always said.
- **`approvals` is finance-and-super-admin only, and scoped.** It also read through
  `is_any_admin()`, so a verification officer read every withdrawal approval in every country.

Both changes make the admin console show **less** than it did. That is the correction, not a
regression.

## [1.0.0] - 2026-09-22 - **contracts v1, binding**

Kimi Code's M8.5 hand-off landed on 2026-09-21 and unblocked Stage B. `contracts/v1/` is now the
agreement; `contracts/v1-preview/` is superseded.

**Most of it is generated.** `contracts/tools/generate_v1.py` replays `supabase/migrations` the way
Postgres does -- CREATE adds, DROP removes, GRANT and REVOKE accumulate -- and emits the RPC
catalogue, the client-readable tables with their column-level privileges, the enums, the buckets
and the realtime topics. CI runs it without `--write` and fails on any difference. The parser was
validated against the one piece of ground truth available: it reproduces the 144-function
`authenticated` execute allowlist that `00_structure_test.sql` asserts against the live database,
exactly, with no difference in either direction.

- **`rpc-catalog/index.json`** -- 121 callable functions with arguments, return shapes, the error
  codes each can raise, the idempotency key where there is one (62 of them), and what the caller
  must be. `rpc-catalog/private.json` lists the 23 `private.*` helpers granted to `authenticated`
  that are **not** callable, so the grant does not read like a mistake.
- **`db-types/tables.json`** -- the 64 tables a client reads directly, with **column-level**
  privileges. Four tables are narrower than they look; `promo_codes` withholds the budget.
- **`enums.json`** (45), **`storage/buckets.json`** (6), **`realtime-events/channels.json`** (5 topics).
- **`state-machines/job.json`** and **`offer.json`** -- authored, because many transitions are
  written in SQL with a variable source state and a generated table could only be partial. The
  reverse check is mechanical and is in CI.
- **`error-codes/`** -- moved from the preview, 109 codes, unchanged in content.
- **`edge-functions.openapi.yaml`** -- the six functions. Exactly one is callable by an app.
- **`fixtures/`** -- expired offer, failed payment, disputed job, suspended provider, and the
  spec's worked money example.

### Corrections this shook out

- **Job transition 9 was wrong in the Phase 1 design doc.** It said `payment_pending -> negotiating`;
  the implementation returns the request to `agreed`, which is right, because `negotiating` means a
  counter-offer is outstanding and after an accepted offer none is. The contract records `agreed`
  and says why. Found by the state-machine cross-check on its first run.
- **`ERR_PROOF_REQUIRED`'s description was stale** and now names both gates.

### For Kimi Code, at M9

- **Ids are UUIDs.** The mocks use `req-1`, `disp-1`, `off-2`. Anything that parses, sorts or routes
  on an id needs checking; deep links are the sharp edge.
- **`messages.id` is `bigint`**, not a UUID, because chat is partitioned. Treat it as an opaque
  string rather than an `int`.
- **Arguments are passed by name**, and an optional one is omitted rather than passed as `null`.
- **A provider reads a request only once the job is funded.** There is no query that returns an
  exact address to a provider who has not been assigned a funded job.
- `CHANGE_REQUESTS.md` is open.

## [1.0.0-preview.18] — 2026-09-22 (preview, not binding)

The Participant column of the RLS matrix, which was never implemented. No new error codes, no
signature changes — a read that the matrix always specified and no policy delivered.

- **`requests` is now readable by the assigned provider.** Through RLS, not a new function: a
  plain select on the request behind a job the caller is assigned to. The gate is
  `jobs.assigned_at`, so it opens when the customer's money is held and not when the offer is
  accepted. Before this, a provider who accepted a delivery could not read the address.
- **`request_media` rows are readable by the assigned provider and by a matched one** — a
  provider with an offer thread. The storage objects were already reachable (Phase 3 widened
  `may_read_request_media` to the feed's own test); it was the rows describing them that were
  customer-only, so the table and the bucket disagreed. They agree now.
- **`job_events` is readable by the provider.** Its provider clause had never evaluated true.
- **A bidding provider still reads no request.** Deliberate and tested. Do not build a surface
  that shows an exact address to a provider who has not been assigned a funded job.
- **Clarification:** `ERR_PROOF_REQUIRED`'s description was stale — it said per-category proof
  sets were future work, and they shipped on 2026-09-18. It now names both gates (the category's
  `proof_requirements` counts and the delivery PIN) and says that `DETAIL` carries the kind and
  the count that is short.

## [1.0.0-preview.17] — 2026-09-22 (preview, not binding)

Phase 7's deterministic layer and the last of the country scope. No new error codes.

- **New client functions, and none of them needs a model.** `get_price_band(category, urgency,
  city)` for the request form's price hint; `get_availability_summary(category, lat, lng, radius)`
  for "are there people nearby"; `rank_offers(request_id)` for the offers board's compare;
  `get_job_summary(request_id)` for the tracking screen; `get_category_requirements(category_id)`.
- **Eight admin KPI functions** — `kpi_jobs_by_state`, `kpi_gmv`, `kpi_funnel`,
  `kpi_verification_queue`, `kpi_disputes`, `kpi_payout_failures`, `kpi_referral_campaign`,
  `kpi_supply_demand`. These are the admin dashboard's numbers whether or not an assistant ever
  asks for them.
- **Note for the offers board (M3):** `rank_offers` returns a `score` and a `factors` object. It
  is **not a price sort** — half the weight is price relative to the offers on the table, and the
  rest is reputation, so a cheap newcomer can beat a dearer veteran and an equally-priced veteran
  beats the newcomer. `factors.cheapest` and `factors.new_provider` are there so the card can say
  *why* rather than presenting a number nobody can argue with. An unrated provider scores a
  neutral 0.6, not zero.
- **Note for the request form (M3):** `get_price_band` returns `basis` — `rules` or `history` —
  and `sample_size`. Show them. A band resting on a country's configured guardrails is a
  suggestion; a band resting on two hundred jobs is a measurement, and a UI that renders both the
  same way is lying about one of them. **It can also return no row at all**, which is the honest
  answer for a category nobody has priced; show no hint rather than a zero.
- **Note for any admin screen:** every `kpi_*` cell below ten comes back **NULL**, not zero.
  A suppressed cell and an empty one are different claims and a dashboard that renders both as
  `0` will confidently report a market that does not exist. Render NULL as "—".

## [1.0.0-preview.16] — 2026-09-22 (preview, not binding)

Phase 9's second pass: the RLS surface, the notification dispatcher, and four signature changes.

- **BREAKING (preview): four client functions take an idempotency key as their first argument.**
  `add_trusted_contact`, `invite_member`, `accept_organization_invite` and
  `start_verification_session` now match every other create and transition on the platform.
  Free today because contracts are non-binding and no client calls the backend yet; it will not
  be free after M8.5, which is why it is done now. Audit N.1.
- **Added** `public.get_provider_card(provider_id)` — **the offers board's missing half.** The RLS
  matrix has named this function since Phase 1 and it did not exist, so a customer comparing
  offers could learn nothing about the providers. Returns name, avatar, trust level, verified
  badge, rating **with its count**, vehicle type, verified business name and member-since.
  A reason is required: you have an offer from them, or a job with them, or you are an admin who
  may read them. Anything else is `ERR_PERMISSION_DENIED`, not an empty row.
- **Added** `ERR_NOTIFICATION_UNDELIVERED` (`surface: internal`). 109 codes in all.
- **Note for the admin dashboard (M8):** `admin_users.country_scope` is enforced now. An officer
  with a scope sees only their countries, on twenty-eight tables. A screen that assumed a
  support agent could see the whole platform will show fewer rows, and that is the fix, not a
  bug. `super_admin` is never scoped.
- **Note for every app:** a business can no longer be renamed after it is verified, so a
  "change legal name" control must be hidden once `verification_status = 'verified'`. RLS matches
  nothing, so the update silently writes nothing rather than erroring — check the row back.

## [1.0.0-preview.15] — 2026-09-22 (preview, not binding)

Phase 9's first hardening pass, the trip trail, and the admin verbs for people and businesses.

- **Added** `ERR_CHARGEBACK_NEEDS_REVIEW` and `ERR_INVALID_AMOUNT` (both `surface: internal`) and
  `ERR_ORGANIZATION_NOT_FOUND`. 108 codes in all.
- **New client functions**: `job_trail(request_id)` for the trip replay, and the admin set —
  `business_verification_queue`, `decide_business_verification`, `suspend_organization`,
  `reinstate_organization`, `admin_organization_summary`, `admin_user_search`,
  `admin_user_summary`, `admin_revoke_user_sessions`.
- **Note for the mobile and web apps (M4, M5):** `job_trail` returns the route **only after the
  job ends**. While it is live, the provider's position comes from the realtime channel, one
  point at a time, exactly as it does today. A tracking screen must not call `job_trail` during a
  job and fall back to realtime on the error; it will get a 403 every time.
- **Note for the admin dashboard (M8):** `admin_user_search` takes at least four characters and
  matches an exact id, a **phone-number suffix** or a **display-name prefix** — not a substring.
  A search box that expects `LIKE '%term%'` behaviour will look broken; say what it matches.
  Every search and every profile read writes an audit row before returning, so a screen that
  polls the summary on a timer is generating audit noise.
- **No behaviour change for a payment client.** The five fixes are all server-side: partition
  scheduling, the refund seam, a chargeback posting, promo/referral stacking, and a health check.

## [1.0.0-preview.14] — 2026-09-22 (preview, not binding)

The referral programme, the admin configuration verbs, and the analytics views. Three new client
surfaces, all additive.

- **Added** `ERR_REFERRAL_CODE_NOT_FOUND`, `ERR_REFERRAL_ALREADY_ATTRIBUTED`, `ERR_REFERRAL_SELF`,
  `ERR_REFERRAL_TOO_LATE`, `ERR_CONFIG_CHANGE_NOT_FOUND`, `ERR_COUNTRY_PACK_INCOMPLETE`.
  105 codes in all.
- **No new enum values.** `referral_commission_status` has been in `enums.json` since Phase 2 and
  is now reachable: `pending → earned → holding → available`, or `reversed`.
- **New client functions** for the referral hub (M5): `my_referral_code()`,
  `claim_referral_code(key, code)`, `my_referrals(limit)`, `my_referral_summary()`. A referrer
  sees their own earnings; a referee never sees what somebody earned from them.
- **New admin functions**: `propose_config_change`, `review_config_change`,
  `config_change_queue`, `country_pack_readiness`, `analytics_report`. Config is a proposal and a
  second signature, never a direct write — the tables still grant no writes to any client role.
- **Note for the admin dashboard (M8):** a change to a commission or referral rate, a country
  going live, or a referral campaign needs **two** approvers, and a change never applies until the
  last one signs. `config_change_queue` returns `approvals_required` and `approvals_given`; show
  both. A refused apply — an incomplete country pack — leaves the change `pending`, not `applied`.
- **`ERR_REFERRAL_SELF` is only the obvious case.** A referral claimed from a handset the referrer
  has also used is accepted and silently blocked, because telling somebody which signal caught
  them is a free oracle. The client sees a success either way.

## [1.0.0-preview.13] — 2026-09-21 (preview, not binding)

The payment provider abstraction and its two Edge Functions. No client-facing change.

- **Added** `ERR_NO_PROVIDER_CONFIGURED` and `ERR_PAYOUT_KEY_UNAVAILABLE`, both
  `surface: internal` and neither with a SQLSTATE: they are worker outcomes recorded on an outbox
  event, not database errors. 99 codes in all.
- **No new client functions.** `payments-webhook` is called by a gateway and `payments-worker` by
  a schedule; the `gateway_*` RPCs they use are granted to `service_role` alone.
- **The Flutterwave and Paystack adapters are not in this release and are not missing by
  accident.** Their endpoint paths, payload shapes and signature schemes are not in the research,
  and spike S-12 settles them against a sandbox that needs merchant accounts.

## [1.0.0-preview.12] — 2026-09-21 (preview, not binding)

Phase 5, part 7: payout accounts, payouts and withdrawals. **Phase 5's database half is complete.**

- **Added** `ERR_PAYOUT_ACCOUNT_NOT_FOUND`, `ERR_PAYOUT_NOT_FOUND`, `ERR_WITHDRAWAL_NOT_FOUND`.
  97 codes in all.
- **Changed to `implemented`**: `ERR_INSUFFICIENT_BALANCE`, `ERR_WITHDRAWAL_BELOW_MINIMUM`.
- **Added enums** `payout_rail`, `payout_status`, `withdrawal_status`. 45 enums in all.
- **New functions** `add_payout_account`, `available_balance(source, currency)`,
  `request_withdrawal`, `approve_withdrawal`.
- **New tables** `payout_accounts` (column-level read — **the ciphertext is granted to nobody**,
  so a user cannot read back their own account number and neither can a stolen session),
  `payouts` and `withdrawals`, all own-rows.
- **`ERR_WITHDRAWAL_NEEDS_APPROVAL` is still not a code and will not become one.** The decision in
  preview.1 stands: a withdrawal awaiting approval is a *status*. It is now a real one —
  `withdrawal_status = 'awaiting_approval'`, returned by `request_withdrawal` — so the app has
  something concrete to switch on. The constant in `suskii_core` should go.
- An unverified payout account cannot receive money: `verified_at` is set by the bank's name
  enquiry, never by a client.

## [1.0.0-preview.11] — 2026-09-21 (preview, not binding)

Phase 5, part 6: disputes.

- **Added** `ERR_DISPUTE_NOT_FOUND`, `ERR_DISPUTE_ALREADY_OPEN`, `ERR_DISPUTE_WINDOW_CLOSED`.
  94 codes in all.
- **Added enums** `dispute_status` (`open`, `under_review`, `resolved`, `withdrawn`) and
  `evidence_kind`. 42 enums in all.
- **New functions** `open_dispute`, `submit_dispute_evidence`, `withdraw_dispute` (client), and
  `dispute_queue`, `assign_dispute`, `resolve_dispute` (dispute officer / super admin).
- **New tables** `disputes` (both parties read it) and `dispute_evidence` (**each side reads only
  its own submissions** — evidence you can read before answering is evidence you can tailor a
  story around).
- **`dispute_officer` gets its scope back.** It lost blanket chat access in preview.5 when support
  was scoped to tickets; it now reads a job's conversation, messages and calls when a dispute
  references that job, and not otherwise.
- Opening a dispute moves the job to `disputed` and **freezes settlement**. Withdrawing restores
  the exact status it froze, not `confirmed`.
- A dispute needs money still held: after settlement the answer is `ERR_DISPUTE_WINDOW_CLOSED`.

## [1.0.0-preview.10] — 2026-09-21 (preview, not binding)

Phase 5, part 5: the item float. Additive, but it changes what a charge means.

- **Added** `ERR_NO_ITEM_FLOAT` (client) and `ERR_ITEM_FLOAT_PENDING` (internal). 91 codes in all.
- **New functions** `submit_float_receipt(key, request_id, spent_minor, storage_path)` (provider)
  and `approve_float_receipt(key, request_id)` (customer).
- **`payments.amount_minor` is no longer the job price.** On a request with `item_float_minor`,
  the charge is job + float + a surcharge covering the gateway's fee on the float (OD-04, so the
  provider is reimbursed exactly what they spend). The new `job_amount_minor`, `float_minor` and
  `float_surcharge_minor` columns say how it divides — **read those, do not subtract**.
- **New columns on `jobs`**: `item_float_spent_minor`, `item_float_receipt_path`,
  `item_float_approved_at`.
- A receipt auto-approves after `float_auto_approve_hours` (24, client-visible), the same shape as
  job auto-confirmation. Earnings do not settle while a float is unapproved.
- `cancel_job` refuses once the float has been released: that is a dispute, not a cancellation.

## [1.0.0-preview.9] — 2026-09-21 (preview, not binding)

Phase 5, part 4: promo codes and tips.

- **`start_payment` gains a fourth argument**, `p_promo_code text DEFAULT NULL`. The three-argument
  form was **dropped**, not overloaded: two overloads with defaults would make
  `start_payment(key, request_id)` ambiguous rather than defaulting. Positional callers are
  unaffected; a client naming arguments is too.
- **New functions** `preview_promo(code, request_id)` → `(discount_minor, currency,
  stacks_with_referral)`, and `add_tip(key, request_id, amount_minor)` → payment id.
- **New tables** `promo_codes` (column-level SELECT: `spent_minor` and `max_uses` are **not**
  granted, because knowing the budget tells a customer exactly when to hurry), `promo_redemptions`
  (own rows) and `tips` (job participants).
- **New columns on `payments`**: `kind` (`job` / `tip`) and `discount_minor`. A tip is a separate
  charge on the same job and may sit alongside the job's payment.
- **Added enum** `discount_kind` (`fixed`, `percent`). 40 enums in all. No new error codes:
  `ERR_PROMO_INVALID` already existed and is now `implemented`.
- A promo **never** reduces provider earnings, and a tip carries **no** commission. Both are spec
  rules, and both are asserted against money-flows 4b and 2.

## [1.0.0-preview.8] — 2026-09-21 (preview, not binding)

Phase 5, part 3: cancelling a paid job, and refunds. Additive.

- **Added** `ERR_REFUND_NOT_FOUND`, `ERR_REFUND_EXCEEDS_PAYMENT` (both `surface: internal`).
  89 codes in all.
- **Added enum** `refund_status` (`pending`, `succeeded`, `failed`). 39 enums in all.
- **New function** `cancel_job(key, request_id, reason_code)` → `(refund_minor, fee_minor,
  currency)`. `reason_code` is a **key**, `^[a-z0-9_]{3,60}$`, not a sentence the user typed.
  `cancel_request` still handles a request nobody has paid for; this is the paid half.
- **What it costs depends on when and who.** A customer cancelling before the provider is
  `en_route` pays nothing; after that, `cancellation_fee_bps` (10% by default, remote-config,
  OD-19) plus the gateway fee comes out of the refund (OD-08). A provider cancelling always
  refunds in full. Show the fee before the user confirms — `cancellation_fee_bps` is
  client-visible for exactly that.
- **New table** `refunds`, readable by the job's participants. A refund is `pending` until the
  gateway confirms it; the money leaves `held_funds` immediately because the platform owes it
  from the moment it cancels.

## [1.0.0-preview.7] — 2026-09-21 (preview, not binding)

Phase 5, part 2: payment records and the webhook intake. Additive.

- **Added** `ERR_PAYMENT_NOT_FOUND` (`surface: internal`). 87 codes in all.
- **Changed to `implemented`**: `ERR_PAYMENT_FAILED`, raised when a gateway reports a charge for
  an amount that is not the job's.
- **New function** `start_payment(key, request_id, method?)` → `(payment_id, amount_minor,
  currency, status)`. It creates an intent and **nothing more**: `checkout_url` is NULL until a
  worker with gateway credentials fills it in, and no such worker exists yet. Calling it again on
  a live intent returns the same one rather than a second charge.
- **New table** `payments`, readable by the job's participants. The client never writes it and
  never confirms a payment: the only path into `paid_held` is a signature-verified webhook.
- `webhook_events` has no policy for any client role, deliberately — a raw gateway payload carries
  whatever the gateway put in it.

## [1.0.0-preview.6] — 2026-09-21 (preview, not binding)

Phase 5's first slice: the double-entry ledger. Additive.

- **Added** `ERR_LEDGER_UNBALANCED`, `ERR_LEDGER_CURRENCY_MISMATCH`, `ERR_LEDGER_EMPTY_ENTRY`,
  all `surface: internal`. 86 codes in all.
- **No new enums in the catalogue**, deliberately: `ledger.owner_kind`, `ledger.account_type` and
  `ledger.transaction_kind` live in the `ledger` schema, which no client role can reach. They are
  not part of the client contract and the generator does not pick them up.
- **New function** `public.my_balances()` → `(account_type, currency, balance_minor)` for the
  caller's own wallet, provider earnings and referral earnings. **Amounts are returned positive**:
  these are liabilities in the books, so the stored balance is negative and the function negates
  it. Do not negate again.

## [1.0.0-preview.5] — 2026-09-21 (preview, not binding)

Phase 8's first slice: support tickets, the scope they open, and suspension. Additive in the
catalogue; **one access change is a tightening, not an addition** — see below.

- **Added** `ERR_TICKET_NOT_FOUND`, `ERR_TICKET_CLOSED` (new category `support`) and
  `ERR_PROVIDER_NOT_FOUND`. 83 codes in all.
- **Added enum** `support_ticket_status` (`open`, `waiting_on_user`, `waiting_on_support`,
  `resolved`, `closed`). 38 enums in all.
- **Breaking for admin surfaces, on purpose:** a `support_agent` can no longer read every
  conversation, message or call. Reading a job's chat now requires a support ticket that names
  that job (RLS matrix §8, a DPIA control). `dispute_officer` loses that access entirely until
  `disputes` exists in Phase 5. An admin console that listed conversations directly must go
  through a ticket instead.

## [1.0.0-preview.4] — 2026-09-21 (preview, not binding)

Phase 6's database half: calls, notification delivery and scheduled errands. Additive.

- **Added** `ERR_CALL_NOT_FOUND` and `ERR_CALL_WINDOW_CLOSED` (implemented), and
  `ERR_PSTN_UNAVAILABLE` (**planned**, see below). 80 codes in all.
- **New category** `communication`.
- **Clarified** `ERR_CALL_IN_PROGRESS`: still `planned`, and now documented as **never raised**.
  `start_call` resolves a simultaneous attempt by returning the live call and setting `is_caller`
  false, rather than refusing the second caller (SH-12). Apps should branch on `is_caller`, not on
  this code.
- **Added enum** `call_status` (`ringing`, `active`, `ended`, `missed`, `declined`, `failed`).
  37 enums in all.
- **Added enum values** `call_incoming` and `call_missed` to `notification_kind`. Adding a value is
  additive, but an app that switches exhaustively on `kind` must handle them.
- **New client-writable column** `profiles.timezone` (IANA name, nullable). Quiet hours are
  evaluated in it; unset, they fall back to the country's first city. Apps should write the device
  zone at sign-in and when it changes.
- `request_pstn_fallback` returns **NULL** when no masked number is allocated, which is every
  case today: no telephony provider is contracted. It does not raise, because raising would
  roll back the `call.pstn_requested` event in the same transaction, and counting how often
  people reach for the phone is the only thing the seam is currently good for. Treat NULL as
  "not available yet"; `ERR_PSTN_UNAVAILABLE` is reserved for a provider that exists and
  refuses.

## [1.0.0-preview.3] — 2026-09-21 (preview, not binding)

Phase 4: safety, the KYC spine and moderation. Additive; nothing that existed changed meaning.

- **Added** `ERR_TRUSTED_CONTACT_LIMIT`, `ERR_SOS_NOT_FOUND` (safety), `ERR_CONSENT_REQUIRED`,
  `ERR_KYC_STEP_INVALID`, `ERR_IDENTITY_ALREADY_REGISTERED` (verification), and
  `ERR_CONTENT_NOT_ALLOWED`, `ERR_MODERATION_CASE_NOT_FOUND`, `ERR_FRAUD_FLAG_NOT_FOUND`
  (moderation and risk). 77 codes in all.
- **New category** `moderation`.
- `ERR_CONTENT_NOT_ALLOWED` carries the rule key in PostgREST's `details`. It is the only refusal
  moderation makes: a held request publishes and a flagged message delivers (OD-21 fail-open), so
  an app must not treat a hold as an error. Retrying the same text produces the same refusal.
- **Added enums** `sos_status`, `sos_partner_integration`, `kyc_decision`, `moderation_action`,
  `moderation_category`, `moderation_case_status`, `fraud_flag_status`. 36 enums in all.

## [1.0.0-preview.2] — 2026-09-18 (preview, not binding)

The marketplace core (Phase 3, ADR-0014) raised codes the catalogue had only reserved, and added
two enums. Additive: nothing that existed changed meaning.

- **Added** `ERR_REQUEST_NOT_FOUND`, `ERR_CATEGORY_NOT_FOUND` (requests), and `ERR_OFFER_NOT_FOUND`,
  `ERR_OFFER_NOT_YOUR_TURN`, `ERR_OFFER_ALREADY_PENDING` (negotiation). 55 codes in all.
- **Changed to `implemented`** (reserved before, raised now): `ERR_ILLEGAL_TRANSITION`,
  `ERR_VERIFICATION_REQUIRED`, `ERR_OFFER_EXPIRED`, `ERR_OFFER_NOT_ACTIVE`,
  `ERR_OFFER_ROUNDS_EXHAUSTED`, `ERR_PRICE_OUT_OF_RANGE`, `ERR_SELF_DEALING_BLOCKED`.
- **Clarified** `ERR_PRICE_OUT_OF_RANGE`: today it is the country hard maximum per category. The
  minimum-viable-payout half needs the commission rate (OD-06).
- **Added enums** `request_channel` (`app`, `web`, `concierge`, `voice`) and `offer_thread_status`
  (`open`, `closed`). 21 enums in all.

## [1.0.0-preview.1] — 2026-09-17 (preview, not binding)

Pinned early because both agents already build against these (PHASE-1-PLAN exception). See `v1-preview/README.md`.

- **Added** `v1-preview/error-codes.json`: 49 codes — 21 implemented (CI-checked against backend code), 22 planned, 6 app-side — with SQLSTATE, HTTP status, retryability and the expected app behaviour.
- **Added** `v1-preview/auth-error-mapping.json`: Supabase Auth error codes mapped to app codes.
- **Added** `v1-preview/enums.json`: 19 enums generated from the migrations.
- **Added** `v1-preview/money.schema.json`: `{ amount_minor, currency }` (resolves review C.7).
- **Decisions:** `ERR_COUNTRY_NOT_SUPPORTED` replaces the app code `ERR_COUNTRY_DISABLED`; a withdrawal awaiting approval is a status, not `ERR_WITHDRAWAL_NEEDS_APPROVAL`.
- **Tooling:** `tools/check_preview.py` and `.github/workflows/contracts.yaml` fail CI on error-code or enum drift.

Planned for v1.0.0:
- db-types, rpc-catalog, edge-functions.openapi.yaml, realtime-events, state-machines, error-codes, storage, fixtures.
- Job and offer state machines with guards, TTLs and side effects.
- Money representation: integer minor units + ISO 4217, with quote and breakdown objects.
