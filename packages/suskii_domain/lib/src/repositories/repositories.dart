import '../entities/bootstrap.dart';
import '../entities/catalog.dart';
import '../entities/chat.dart';
import '../entities/concierge.dart';
import '../entities/contact_phone.dart';
import '../entities/dispute.dart';
import '../entities/item_float.dart';
import '../entities/meet/meet_safety.dart';
import '../entities/meetup.dart';
import '../entities/notification.dart';
import '../entities/offer.dart';
import '../entities/organization.dart';
import '../entities/payment.dart';
import '../entities/payout_account.dart';
import '../entities/promo.dart';
import '../entities/proof.dart';
import '../entities/provider_tools.dart';
import '../entities/rating.dart';
import '../entities/referral.dart';
import '../entities/request.dart';
import '../entities/safety.dart';
import '../entities/settings.dart';
import '../entities/support.dart';
import '../entities/user.dart';
import '../entities/verification.dart';
import '../entities/wallet.dart';
import '../enums.dart';
import '../geo_point.dart';
import '../money.dart';

/// ---------------------------------------------------------------------------
/// Repository interfaces — one per feature. Screens depend ONLY on these.
/// Mock implementations live in packages/suskii_data; Supabase implementations
/// arrive when official contracts land (milestone M9).
///
/// Convention: methods that change money, state, verification, ratings or
/// permissions are ACTION REQUESTS — the server validates, mutates and returns
/// the new state. Clients never assign statuses or amounts locally.
///
/// Every mutating method takes a required `idempotencyKey` (UUIDv7, see
/// `newIdempotencyKey()` in suskii_core): one key per user intent, reused
/// only when retrying that same intent. The server deduplicates on it.
/// ---------------------------------------------------------------------------

enum AuthStatus { unknown, signedOut, signedIn }

class AuthState {
  const AuthState({required this.status, this.user});

  final AuthStatus status;
  final AppUser? user;
}

class CreateRequestInput {
  const CreateRequestInput({
    required this.categoryId,
    required this.description,
    required this.pickup,
    this.destination,
    this.isCustomCategory = false,
    this.customCategoryLabel,
    this.mediaPaths = const <String>[],
    this.urgency = Urgency.standard,
    this.scheduledAt,
    this.preferredPrice,
    this.itemFloat,
    this.declaredValue,
    this.viaAskSuskii = false,
  });

  final String categoryId;
  final bool isCustomCategory;

  /// Posted from Ask Suskii's publish card: recorded as `created_via`
  /// `concierge` (the server default is `app`), so the errands Ask Suskii
  /// secured can be counted.
  final bool viaAskSuskii;

  /// The customer's own label when [isCustomCategory] is set (the backend's
  /// `p_custom_category_label`). Separate from [description] so the server
  /// stores a clean label instead of a "label: description" prefix.
  final String? customCategoryLabel;
  final String description;
  final List<String> mediaPaths;
  final PlaceRef pickup;
  final PlaceRef? destination;
  final Urgency urgency;
  final DateTime? scheduledAt;
  final Money? preferredPrice;
  final Money? itemFloat;
  final Money? declaredValue;

  /// Every field, so that a draft is replaced when any of them changes.
  Object get _fields => (
    categoryId,
    isCustomCategory,
    viaAskSuskii,
    customCategoryLabel,
    description,
    mediaPaths.join('\n'),
    pickup,
    destination,
    urgency,
    scheduledAt,
    preferredPrice,
    itemFloat,
    declaredValue,
  );

  @override
  bool operator ==(Object other) =>
      other is CreateRequestInput && other._fields == _fields;

  @override
  int get hashCode => _fields.hashCode;
}

abstract interface class BootstrapRepository {
  /// [countryCode] is the country chosen before sign-in (ISO 3166-1
  /// alpha-2). A signed-in profile's own country wins over it server-side;
  /// without either, the first open country is used rather than failing.
  Future<AppBootstrap> getBootstrap({String? countryCode});
  Stream<AppNotification> watchNotifications();
}

enum SocialProvider { google, apple }

abstract interface class AuthRepository {
  Stream<AuthState> authStateChanges();

  /// [countryCode] and [language] travel as sign-up metadata: the server
  /// creates the profile in that country (it cannot be changed from a
  /// client afterwards).
  Future<void> requestEmailOtp(
    String email, {
    String? countryCode,
    String? language,
  });
  Future<AppUser> verifyEmailOtp(String email, String code);

  /// Email and password (2026-12-01); there is no sign-in with a phone
  /// number. A wrong password and an email with no account are the same
  /// [ErrorCodes.invalidCredentials], so a sign-in never says which.
  Future<AppUser> signInWithPassword(String email, String password);

  /// Creates an account and emails a six digit code to confirm it
  /// ([confirmSignUp]). Completes normally for an email that already has an
  /// account too (no account enumeration): no code is sent then, and the
  /// screen points to sign-in and "Forgot password".
  Future<void> signUpWithPassword(
    String email,
    String password, {
    String? countryCode,
    String? language,
  });
  Future<AppUser> confirmSignUp(String email, String code);
  Future<void> resendSignUpCode(String email);

  /// Emails a six digit code that lets the person choose a password, whether
  /// or not the email has an account. It is also how an account made by
  /// email code, before passwords, sets its first one.
  Future<void> requestPasswordReset(String email);

  /// Checks the reset code and signs in, so [updatePassword] can follow.
  Future<AppUser> verifyPasswordReset(String email, String code);
  Future<void> updatePassword(String newPassword);

  /// Exchanges an OpenID Connect ID token from Google or Apple for a session
  /// (the native SDK on the device obtains it). [rawNonce] is the unhashed
  /// nonce whose SHA-256 the provider embedded in the token (Apple).
  ///
  /// These tokens carry no sign-up metadata, so a new account has no country:
  /// [countryCode] and [language] are applied once through
  /// `set_initial_country` when the profile has none.
  Future<AppUser> signInWithIdToken(
    SocialProvider provider, {
    required String idToken,
    String? accessToken,
    String? rawNonce,
    String? countryCode,
    String? language,
  });
  Future<void> signOut();
}

abstract interface class UserRepository {
  Future<AppUser> getProfile();
  Stream<AppUser> watchProfile();

  /// Throws AppError(ERR_PROVIDER_NOT_VERIFIED) when switching to provider
  /// mode without completed provider KYC.
  Future<UserMode> setActiveMode(
    UserMode mode, {
    required String idempotencyKey,
  });

  /// Sets the caller's display name (trimmed, 1–80 characters — the
  /// `profiles` column check). Returns the updated profile.
  Future<AppUser> updateDisplayName(String displayName);

  /// Answers the first-run "How would you like to use Suskii Errands?"
  /// screen (`select_initial_role`). Answered once: a later answer changes
  /// nothing. Choosing [UserMode.provider] does not switch modes — provider
  /// mode still waits for approval — it records where to take the person.
  /// Returns the updated profile.
  Future<AppUser> selectInitialRole(
    UserMode role, {
    required String idempotencyKey,
  });

  /// Saves the caller's own phone number for Suskii's safety and support
  /// team (`set_contact_phone`, OD-79): typed by the person, stored
  /// encrypted, never a way to sign in. [phoneE164] is what
  /// [mobileNumberToE164] made of the typed number. Replacing a number
  /// leaves it unconfirmed. Throws AppError(ERR_INVALID_ARGUMENT) when the
  /// server does not take the number.
  Future<ContactPhone> setContactPhone(
    String phoneE164, {
    required String idempotencyKey,
  });

  /// The caller's own number as the server shows it back, masked
  /// (`my_contact_phone`), or null when none is on file.
  Future<ContactPhone?> myContactPhone();

  /// Moves the caller to another open country (`change_my_country`), for
  /// somebody who has travelled. Throws AppError(ERR_COUNTRY_CHANGE_BLOCKED)
  /// while a request, job or offer is still under way in the current one.
  /// The Meet area is cleared and has to be set again in the new country.
  Future<AppUser> changeCountry(
    String countryCode, {
    required String idempotencyKey,
  });

  /// The open country a GPS point is in (`country_at_point`), or null.
  Future<String?> countryAtPoint(double latitude, double longitude);
}

abstract interface class RequestRepository {
  Future<List<JobRequest>> getMyActiveJobs();
  Future<List<JobRequest>> getMyRequestHistory({
    String? cursor,
    int limit = 20,
  });

  /// One request, now and whenever it changes. Where the caller may not read
  /// it, as a provider before the payment, the stream says so once with
  /// AppError(ERR_REQUEST_NOT_FOUND) and goes on: it may still open.
  Stream<JobRequest> watchJob(String jobId);

  /// Always creates a DRAFT. Unverified customers may draft (and use the
  /// concierge); verification gates publishing, not creating (review 2.14).
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  });

  /// Transitions DRAFT → PUBLISHED. Throws AppError(ERR_VERIFICATION_REQUIRED)
  /// when the customer's verification is not VERIFIED, so the UI can route to
  /// the verification flow instead of showing a generic denial.
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  });

  /// Places a DRAFT for a business (or, with a null organization, makes it
  /// personal again). Call after [createRequest] and before
  /// [publishRequest]. Throws AppError(ERR_ORGANIZATION_SUSPENDED) for a
  /// suspended business and AppError(ERR_ORG_ROLE_REQUIRED) when the caller
  /// neither owns nor dispatches for it.
  Future<void> setRequestBusinessDetails(
    String jobId,
    RequestBusinessDetails details, {
    required String idempotencyKey,
  });

  /// The business a request was placed for, with its PO, cost centre,
  /// on-site contact and invoice flag; null for a personal request. Read by
  /// the customer's request page (RLS: the customer, the business's owner and
  /// dispatchers, and the assigned provider).
  Future<RequestBusinessDetails?> getRequestBusinessDetails(String jobId);

  /// Cancellation is a server decision (fees depend on state and timing).
  Future<JobRequest> cancelRequest(
    String jobId,
    String reasonKey, {
    required String idempotencyKey,
  });
}

abstract interface class OfferRepository {
  Stream<List<Offer>> watchOffers(String requestId);

  /// Server-ranked live offers for one of the caller's own requests
  /// (`rank_offers`). Rows are in server score order — display as-is, never
  /// re-sort. Throws AppError(ERR_REQUEST_NOT_FOUND) when the request does
  /// not exist or belongs to someone else.
  Future<List<RankedOffer>> getRankedOffers(String requestId);
  Future<Offer> acceptOffer(String offerId, {required String idempotencyKey});
  Future<Offer> declineOffer(String offerId, {required String idempotencyKey});
  Future<Offer> counterOffer({
    required String offerId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  });

  /// Author pulls a pending offer before acceptance (offer machine #5).
  Future<Offer> withdrawOffer(String offerId, {required String idempotencyKey});

  /// The customer drops the bid they picked (by countering it) and goes back
  /// to every bid (`release_pick`). Their outstanding counter is withdrawn;
  /// the other providers' bids come back live. False when nothing was picked.
  Future<bool> releasePick(String requestId, {required String idempotencyKey});
}

abstract interface class ProviderRepository {
  Future<ProviderHomeSummary> getHomeSummary();
  Stream<List<JobRequest>> watchNearbyRequests();

  /// The signed-in provider's own offers across all requests, newest first.
  /// Re-emits while it is watched, as [OfferRepository.watchOffers] does for
  /// the customer: a counter-offer lapses in minutes, so it has to reach a
  /// screen that is already open.
  Stream<List<Offer>> watchMyOffers();

  /// What the signed-in provider's offers are about, newest first: the
  /// errand as the feed showed it to them, and where it stands. The request
  /// itself is closed to them until the customer has paid.
  Future<List<OfferRequest>> getMyOfferRequests();

  /// Jobs of the signed-in provider from the accepted offer on, until
  /// terminal, newest activity first. Re-emits on every job event. One whose
  /// customer has not paid is there as [AcceptedErrand.asUnpaidJob] tells it.
  Stream<List<JobRequest>> watchMyJobs();

  /// Terminal jobs of the signed-in provider, newest first. Cursor is the
  /// id of the last job of the previous page (same shape as
  /// [RequestRepository.getMyRequestHistory]).
  Future<List<JobRequest>> getMyJobsHistory({String? cursor, int limit = 20});

  Future<Offer> submitOffer({
    required String requestId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  });

  /// Throws AppError(ERR_KYC_EXPIRED / ERR_SELFIE_CHECK_REQUIRED /
  /// ERR_PROVIDER_BUSY_AS_CUSTOMER) when going online is not allowed.
  Future<bool> setOnline(bool online, {required String idempotencyKey});
}

/// Outcome of a handover-PIN verification (mirrors `verify_pin`'s jsonb
/// result). A wrong PIN is reported here rather than thrown, because raising
/// would roll back the server's attempt counter; the exhausted case is the
/// exception, ERR_PIN_ATTEMPTS_EXCEEDED.
class PinVerificationResult {
  const PinVerificationResult({
    required this.verified,
    required this.status,
    required this.attemptsRemaining,
  });

  final bool verified;

  /// The job's status after the call — a verified pickup PIN has already
  /// moved it to IN_PROGRESS.
  final JobStatus status;
  final int attemptsRemaining;
}

abstract interface class JobProgressRepository {
  /// Provider requests a status change; the server runs the state machine.
  ///
  /// IN_PROGRESS → COMPLETED_BY_PROVIDER additionally requires the job's
  /// proof-of-execution to be complete (spec: job_lifecycle.proof): every
  /// [ServiceCategory.proofRequirements] kind must have enough [Proof]s
  /// submitted via [submitProof], and when the job has a destination the
  /// delivery handover PIN must have been verified via [verifyHandoverPin].
  /// Violations throw AppError(ERR_PROOF_REQUIRED).
  ///
  /// ARRIVED is checked against the pickup geofence: pass the device
  /// [location], or — when it cannot be had — a [reasonCode] for a manual
  /// arrival, which the server records for any later dispute. With neither
  /// the server refuses with ERR_NOT_AT_PICKUP.
  ///
  /// It answers nothing: the errand itself is watched where it is shown.
  Future<void> requestStatusChange(
    String jobId,
    JobStatus target, {
    required String idempotencyKey,
    GeoPoint? location,
    String? reasonCode,
  });

  /// Customer confirms completion (may be auto-confirmed server-side too).
  Future<void> confirmCompletion(
    String jobId, {
    required String idempotencyKey,
  });

  /// PIN verification for pickup/delivery. [kind] selects which PIN: the
  /// pickup PIN starts the work (a verified pickup PIN moves the job to
  /// IN_PROGRESS — that transition is not settable directly), the delivery
  /// PIN satisfies the completion gate on jobs with a destination.
  ///
  /// A WRONG PIN is a result, not an error (mirrors `verify_pin`, which
  /// returns rather than raises so the attempt counter survives): check
  /// [PinVerificationResult.verified] and render
  /// [PinVerificationResult.attemptsRemaining]. The terminal case raises
  /// AppError(ERR_PIN_ATTEMPTS_EXCEEDED) instead. Server-side attempt limits
  /// apply: a wrong PIN consumes an attempt, but a retry with the SAME
  /// [idempotencyKey] replays the earlier result without spending another.
  Future<PinVerificationResult> verifyHandoverPin(
    String jobId,
    String pin, {
    required HandoverPinKind kind,
    required String idempotencyKey,
  });

  /// Reveals a handover PIN (mirrors `reveal_job_pin`). PINs are never stored
  /// on the [JobRequest] entity — the server generates/rotates them and hands
  /// one out only on demand. [kind] selects the pickup or delivery PIN.
  /// Throws AppError(ERR_ILLEGAL_TRANSITION) when the job is not in a state
  /// where that PIN exists.
  Future<String> revealHandoverPin(
    String jobId, {
    required HandoverPinKind kind,
  });

  /// Records a proof-of-execution row (mirrors the backend's
  /// `submit_proof`). Provider-only, only while the job is IN_PROGRESS or
  /// COMPLETED_BY_PROVIDER; [storagePath] must be namespaced under the job
  /// (`<jobId>/…`) — the server signs uploads only into that prefix.
  /// Throws AppError(ERR_PERMISSION_DENIED) for a foreign job or an
  /// out-of-prefix path, AppError(ERR_ILLEGAL_TRANSITION) outside the
  /// execution window.
  Future<Proof> submitProof({
    required String jobId,
    required ProofKind kind,
    required String storagePath,
    required String idempotencyKey,
    DateTime? capturedAt,
    double? lat,
    double? lng,
  });

  /// Proofs attached to a job, visible to its two participants.
  Future<List<Proof>> getProofs(String jobId);

  /// The provider's side of a job's money (`get_job_earnings`, ADR-0040): the
  /// agreed price, the commission and what the provider receives. Null for
  /// anybody else, the customer included, and before the commission is
  /// snapshotted at payment. Never carries the customer's service charge.
  Future<PriceBreakdown?> getJobEarnings(String jobId);
}

abstract interface class TrackingRepository {
  /// Where the provider of an active job is: the last place they were seen,
  /// at once, then each position their phone sends over the job's private
  /// Realtime channel (ADR-0009). Their phone sends one when it moves, so
  /// while the channel is quiet the last one is asked for again. Nothing
  /// comes before they set off.
  Stream<LivePosition> watchProviderLocation(String jobId);

  /// The provider's side: [fix] goes to the job's channel for the customer's
  /// map, and a movement-gated heartbeat keeps the matching position and the
  /// trip trail current. Not a transition and not money, so no idempotency
  /// key; the server drops a heartbeat that has not moved.
  Future<void> publishProviderLocation(String jobId, LiveFix fix);

  /// An online provider between jobs: the heartbeat alone, no job channel.
  /// Matching only considers a position younger than two minutes, so an
  /// online provider who never reports one is never told about a request.
  Future<void> reportPosition(LiveFix fix);
}

abstract interface class ChatRepository {
  Stream<List<ChatMessage>> watchMessages(String jobId);
  Future<ChatMessage> sendMessage({
    required String jobId,
    required ChatMessageType type,
    required String idempotencyKey,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  });

  /// Tells the other side the caller has read up to the newest message, which
  /// is what draws their "Read". Moving the pointer to the same place twice
  /// changes nothing, so it takes no idempotency key.
  Future<void> markMessagesRead(String jobId);
}

/// ---------------------------------------------------------------------------
/// Payments, ratings, calls, safety (milestone M4)
/// ---------------------------------------------------------------------------

/// Job payments. Server-initialized only: the client picks a method and asks;
/// the server creates the payment with the gateway and status changes arrive
/// via [watchPaymentForJob] (webhook + server-side verify). The client NEVER
/// marks a payment successful.
abstract interface class PaymentRepository {
  Future<Payment?> getPaymentForJob(String jobId);
  Stream<Payment?> watchPaymentForJob(String jobId);

  /// What [code] would take off this job's price, before paying. The server
  /// computes it; throws AppError(ERR_PROMO_INVALID) for a code that is
  /// unknown, expired, used up or not for this country.
  Future<Money> previewPromo({required String jobId, required String code});

  /// What the customer will be charged for this job, line by line, before
  /// paying: the price, a [promoCode]'s discount, the service charge, goods
  /// money and the total (ADR-0040). Computed by the server with the same
  /// function that charges, so the total is what [initializePayment] asks
  /// for. Throws AppError(ERR_PROMO_INVALID) for a code that will not apply.
  Future<PaymentQuote> getPaymentQuote({
    required String jobId,
    String? promoCode,
  });

  /// Throws AppError(ERR_INVALID_STATE) unless the job is AGREED (first
  /// attempt) or PAYMENT_PENDING (retry within the TTL); verification-gated
  /// like publishing. [promoCode] is applied by the server, which charges the
  /// discounted amount; the provider's earnings do not change (the platform
  /// funds the discount).
  Future<PaymentSession> initializePayment({
    required String jobId,
    required PaymentMethod method,
    required String idempotencyKey,
    String? promoCode,
  });

  /// The gateway's hosted page for a pending payment of the caller's, asked
  /// for again (after a restart, or when the first answer had none). Null
  /// when there is none to give.
  Future<String?> getCheckoutUrl({
    required String paymentId,
    required String jobId,
  });

  /// "I'm back from the payment page": the server asks the gateway now
  /// instead of waiting for the webhook. Throttled server-side, so calling it
  /// on every return is safe. The client still only watches the result.
  Future<PaymentVerification> verifyPayment(String paymentId);
}

/// The goods money on an errand with an item float (OD-04). The provider
/// files what the goods cost with a photo of the receipt; the customer
/// approves it, or the server does once
/// `AppBootstrap.floatAutoApproveHours` have passed since the provider marked
/// the job complete, or since the receipt was filed when that was later.
/// Approval releases the float: the provider is reimbursed
/// what they spent and the rest is refunded to the customer. When the goods
/// cost more than the float, the provider asks for a top-up, which is never
/// charged until the customer approves it and pays it on the payment page.
///
/// Every call takes one idempotency key per intent, reused on retry. A
/// receipt for a different amount or photo is a different intent.
abstract interface class ItemFloatRepository {
  /// The job's goods money for its customer or provider. Null when the job
  /// has no item float.
  Stream<ItemFloat?> watchItemFloat(String jobId);

  /// The provider files what the goods cost (zero up to the float), with the
  /// receipt photo already uploaded to [UploadBucket.receipts] under the
  /// job's folder (`<jobId>/...`). [receiptPath] may be null only when
  /// nothing was bought (spent zero): no goods, no receipt.
  /// Allowed while the job is IN_PROGRESS or COMPLETED_BY_PROVIDER, and it
  /// may be filed again until approved, except while a top-up asked against
  /// it is requested, approved or paid. A job CONFIRMED with no receipt takes a
  /// first one, never a second (the customer confirmed on what they saw).
  /// Throws AppError(ERR_NO_ITEM_FLOAT), ERR_INVALID_ARGUMENT (above the
  /// float, no photo for goods bought, or a path outside the job's folder),
  /// ERR_ILLEGAL_TRANSITION (already released, a top-up open, or the wrong
  /// status) and ERR_JOB_NOT_FOUND.
  Future<void> submitReceipt({
    required String jobId,
    required Money spent,
    required String? receiptPath,
    required String idempotencyKey,
  });

  /// The customer approves the filed receipt, which releases the float.
  /// Throws AppError(ERR_REQUEST_NOT_FOUND) for anybody else and
  /// ERR_ILLEGAL_TRANSITION when there is nothing to approve yet.
  Future<void> approveReceipt(String jobId, {required String idempotencyKey});

  /// The provider asks the customer for the goods money above the float,
  /// with the receipt. One per job, and returns its id; allowed in the same
  /// statuses as [submitReceipt], a CONFIRMED job with no receipt included.
  /// Throws
  /// AppError(ERR_FLOAT_TOP_UP_EXISTS), ERR_FLOAT_TOP_UP_TOO_LARGE,
  /// ERR_INVALID_ARGUMENT (not above the float), ERR_ILLEGAL_TRANSITION,
  /// ERR_NO_ITEM_FLOAT and ERR_JOB_NOT_FOUND.
  Future<String> requestTopUp({
    required String jobId,
    required Money spent,
    required String receiptPath,
    required String idempotencyKey,
  });

  /// The customer answers a top-up. Approving creates the top-up payment and
  /// returns its id, to be paid on the payment page; declining returns null,
  /// and the provider is reimbursed the float. Throws
  /// AppError(ERR_FLOAT_TOP_UP_NOT_FOUND) and ERR_ILLEGAL_TRANSITION (already
  /// answered, past its deadline, or the job has moved on).
  Future<String?> respondToTopUp({
    required String topUpId,
    required bool approve,
    required String idempotencyKey,
  });
}

/// Where the caller is paid. Adding is server-validated and verified
/// asynchronously by the gateway's name enquiry; nothing is ever deleted
/// (an account is archived, so past payouts still say where they went).
abstract interface class PayoutAccountRepository {
  /// The caller's live (not archived) accounts, default first.
  Future<List<PayoutAccount>> getMyAccounts();

  /// The banks and mobile money operators [countryCode] pays out to.
  Future<List<PayoutInstitution>> getInstitutions(String countryCode);

  /// Throws AppError(ERR_INVALID_ARGUMENT) for a number, holder name or
  /// operator the server refuses or an account already registered,
  /// ERR_RATE_LIMITED past five live accounts or three new ones a day.
  Future<String> addAccount(
    NewPayoutAccount input, {
    required String idempotencyKey,
  });

  /// Throws AppError(ERR_PAYOUT_ACCOUNT_NOT_FOUND).
  Future<void> archiveAccount(String accountId);

  /// Throws AppError(ERR_PAYOUT_ACCOUNT_NOT_FOUND).
  Future<void> setDefaultAccount(String accountId);
}

/// Two-way ratings (spec: added_features). One rating per party per job;
/// the aggregate on profiles is server-computed (Bayesian averaging).
abstract interface class RatingRepository {
  Future<Rating?> getMyRatingForJob(String jobId);
  Future<Rating> submitRating({
    required String jobId,
    required int stars,
    required String idempotencyKey,
    List<String> tagKeys = const <String>[],
    String? comment,
  });
}

/// SOS + live trip sharing (spec: safety). Triggering SOS is an action
/// request: the server records the incident and puts it on Suskii's safety
/// console, and sends nothing to a partner or to trusted contacts. The
/// client renders the alert state and the country pack's emergency numbers.
abstract interface class SafetyRepository {
  /// [location] is sent only when given, as the alert's one point.
  Future<SosAlert> triggerSos({
    required String jobId,
    required String idempotencyKey,
    GeoPoint? location,
  });

  /// The signed-in person's own open alert on a job, if any (null once
  /// closed). Never the other participant's: the server shows an alert only
  /// to the person who raised it and to staff.
  Stream<SosAlert?> watchActiveSos(String jobId);

  /// Shareable, expiring tracking link for trusted contacts.
  Future<TripShare> createTripShareLink(
    String jobId, {
    required String idempotencyKey,
  });

  /// The link stops working at once, for everybody who has it.
  Future<void> stopTripShare(String shareId);

  /// Reports [userId] to staff, naming the errand it happened on. The other
  /// person is never told.
  Future<void> reportUser({
    required String userId,
    required String requestId,
    required UserReportReason reason,
    required String idempotencyKey,
    String? details,
  });

  /// Blocks [userId]: no message and no offer passes between the two any
  /// more, in either direction, and they are not matched again. The other
  /// person is never told. Asking twice changes nothing, so it takes no key.
  Future<void> blockUser(String userId, {UserReportReason? reason});

  Future<void> unblockUser(String userId);

  /// Whether the signed-in person has blocked [userId]. That somebody has
  /// blocked them is not something the server tells.
  Future<bool> hasBlocked(String userId);
}

/// A live masked call. The access token is minted server-side, room-scoped
/// and short-lived; the client holds only an opaque session id.
class CallSession {
  const CallSession({
    required this.sessionId,
    required this.jobId,
    required this.expiresAt,
  });

  final String sessionId;
  final String jobId;
  final DateTime expiresAt;
}

class CallEvent {
  const CallEvent({required this.state, this.reasonKey});

  final CallState state;

  /// Localizable reason key when [state] is failed.
  final String? reasonKey;
}

/// Vendor-neutral masked-call adapter (LiveKit plugs in behind this; the
/// PSTN fallback is a server-side decision surfaced as a call event).
/// Rules enforced server-side (spec: communication.voice_calls): only the
/// two job participants, only from provider-selected until 24h after
/// completion, one active call per job — violations throw
/// AppError(ERR_PERMISSION_DENIED / ERR_CALL_IN_PROGRESS). No recording.
abstract interface class CallAdapter {
  Future<CallSession> startCall(String jobId, {required String idempotencyKey});
  Stream<CallEvent> events(String sessionId);
  Future<void> setMuted(String sessionId, {required bool muted});
  Future<void> endCall(String sessionId);
}

abstract interface class WalletRepository {
  Future<WalletSummary> getSummary();
  Future<List<WalletTransaction>> getTransactions({
    String? cursor,
    int limit = 20,
  });

  /// Withdrawals require KYC + name-matched payout account (server-enforced).
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  });
}

abstract interface class ReferralRepository {
  Future<ReferralSummary> getSummary();

  /// Records who invited this person, by [code] (`referralCodeFrom`). Once,
  /// and only before their first errand or job.
  Future<void> claimCode(String code, {required String idempotencyKey});
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  });
}

/// ---------------------------------------------------------------------------
/// Wallet, referrals, disputes, support, promos, settings (milestone M5)
/// ---------------------------------------------------------------------------

/// Dispute center (spec: added_features). Opening a dispute is an action
/// request — the server freezes the payout, starts the SLA clock and moves
/// the job to DISPUTED.
abstract interface class DisputeRepository {
  /// Every dispute this person is party to, on either side, newest first.
  Future<List<Dispute>> getMyDisputes();

  /// One dispute as its participant sees it. Anybody else, staff included,
  /// gets `ERR_DISPUTE_NOT_FOUND`.
  Future<Dispute> getDispute(String disputeId);

  /// The latest dispute on a job, as this person sees it, then on change.
  Stream<Dispute?> watchDispute(String jobId);
  Future<Dispute> openDispute({
    required String jobId,
    required String reasonKey,
    required String idempotencyKey,
    String? details,
    List<String> evidencePaths = const <String>[],
  });

  /// Uploads one photo into this person's own folder of the dispute and
  /// files it. [clientUuid] names both the object and the filing, so a retry
  /// with the same uuid neither uploads twice nor files twice: keep it for
  /// as long as the same bytes are being retried, and mint a new one for a
  /// different photo. [bytes] must already be stripped of metadata.
  Future<void> submitEvidencePhoto({
    required String disputeId,
    required String clientUuid,
    required List<int> bytes,
    required String contentType,
  });

  /// Files a written note as evidence.
  Future<void> submitEvidenceNote({
    required String disputeId,
    required String note,
    required String idempotencyKey,
  });

  /// The opener takes the dispute back while nobody has picked it up yet.
  Future<void> withdrawDispute({
    required String disputeId,
    required String idempotencyKey,
  });
}

/// Help-center tickets with AI first-line triage (the mock replies with a
/// triage message; human handoff is server-side).
abstract interface class SupportRepository {
  Future<List<SupportTicket>> getTickets();
  Stream<List<SupportTicket>> watchTickets();

  /// [jobId] names the errand the ticket is about, one of the person's own.
  Future<SupportTicket> createTicket({
    required String subject,
    required String body,
    required String idempotencyKey,
    String? jobId,
  });
  Future<SupportTicket> replyToTicket(
    String ticketId,
    String body, {
    required String idempotencyKey,
  });
}

/// Promo codes (spec: added_features). Redemption validity is a server
/// decision — unknown, expired or already-redeemed codes throw
/// AppError(ERR_PROMO_INVALID).
abstract interface class PromoRepository {
  Future<List<Promo>> getPromos();
  Future<Promo> redeemPromo(String code, {required String idempotencyKey});
}

/// Settings: notification preferences, trusted contacts, account deletion
/// and data export (spec: added_features / communication.notifications).
abstract interface class SettingsRepository {
  Future<NotificationPreferences> getNotificationPreferences();
  Future<NotificationPreferences> updateNotificationPreferences(
    NotificationPreferences preferences, {
    required String idempotencyKey,
  });

  /// Up to 5 contacts; the 6th throws AppError(ERR_INVALID_STATE).
  Future<List<TrustedContact>> getTrustedContacts();
  Future<TrustedContact> addTrustedContact({
    required String name,
    required String phoneE164,
    required String idempotencyKey,
  });
  Future<void> removeTrustedContact(
    String contactId, {
    required String idempotencyKey,
  });

  /// In-app account deletion with a grace period (spec: store_readiness).
  /// Returns the scheduled deletion date; signing back in before it cancels.
  Future<DateTime> requestAccountDeletion({required String idempotencyKey});

  /// GDPR-style data export. Returns an opaque export reference.
  Future<String> requestDataExport({required String idempotencyKey});

  /// Cancels a scheduled account deletion. True when one was cancelled,
  /// false when nothing was scheduled.
  Future<bool> cancelAccountDeletion({required String idempotencyKey});
}

/// ---------------------------------------------------------------------------
/// Provider tools + business console (milestone M6)
/// ---------------------------------------------------------------------------

/// Provider tools (spec: added_features). All stats/quotes are computed
/// server-side; the client sets preferences and renders results.
abstract interface class ProviderToolsRepository {
  /// Weekly availability windows (empty list = always available).
  Future<List<AvailabilitySlot>> getAvailability();
  Future<List<AvailabilitySlot>> setAvailability(
    List<AvailabilitySlot> slots, {
    required String idempotencyKey,
  });

  /// Earnings goal; progress is computed server-side on every read.
  Future<EarningsGoal?> getEarningsGoal();
  Future<EarningsGoal> setEarningsGoal(
    Money target,
    GoalPeriod period, {
    required String idempotencyKey,
  });

  /// Demand heatmap zones for the provider's service area.
  Future<List<DemandZone>> getDemandHeatmap();

  /// Performance insights snapshot (acceptance, completion, rating…).
  Future<ProviderInsights> getInsights();

  /// Instant payout (spec: paid feature). Quote first — the fee and net are
  /// server-computed; then request. Throws AppError(ERR_INSUFFICIENT_BALANCE)
  /// or AppError(ERR_KYC_INCOMPLETE) when not allowed.
  Future<InstantPayoutQuote> quoteInstantPayout(Money amount);
  Future<WalletTransaction> requestInstantPayout(
    Money amount, {
    required String idempotencyKey,
  });
}

/// Business console (spec: business_accounts_and_fleets). Business providers
/// only — every method throws AppError(ERR_PERMISSION_DENIED) for individual
/// providers. Owner/dispatcher capabilities are enforced server-side.
abstract interface class OrganizationRepository {
  Future<Organization?> getMyOrganization();
  Future<List<OrgMember>> getMembers();

  /// Registers a business with the caller as its owner. The registration
  /// number is sealed server-side; one number, one business.
  Future<Organization> registerOrganization({
    required String legalName,
    required String registrationNumber,
    required String idempotencyKey,
  });

  /// Businesses the caller owns or dispatches for, oldest first.
  Future<List<BusinessAccount>> getMyBusinessAccounts();

  /// Registers a business (caller becomes owner) or, for a number the
  /// caller already owns, adds the other purpose and fills in details.
  /// Returns the organization id. Throws
  /// AppError(ERR_ORGANIZATION_ALREADY_REGISTERED) when another business
  /// holds the number and AppError(ERR_ALREADY_IN_ORGANIZATION) when the
  /// caller already belongs to a different one. A provider business cannot
  /// send offers until Suskii verifies it (ERR_ORGANIZATION_NOT_VERIFIED).
  Future<String> registerBusiness(
    BusinessRegistrationInput input, {
    required String idempotencyKey,
  });

  /// Invitations waiting for the caller.
  Future<List<OrgInvitation>> getMyInvitations();

  /// Accepts an invitation; the caller becomes a member in the invited role.
  Future<Organization> acceptInvitation(
    String organizationId, {
    required String idempotencyKey,
  });

  /// Invites a worker or dispatcher by email address; only the owner may. The
  /// answer is the same whether or not the address has an account: a pending
  /// member under a masked address.
  Future<OrgMember> inviteMember({
    required String email,
    required BusinessRole role,
    required String idempotencyKey,
  });
  Future<void> removeMember(String userId, {required String idempotencyKey});

  /// Dispatcher action: assign an org-accepted job to a verified worker.
  /// Throws AppError(ERR_INVALID_STATE) when the job is not assignable.
  Future<JobRequest> assignJob({
    required String jobId,
    required String workerId,
    required String idempotencyKey,
  });

  /// Org-accepted jobs awaiting dispatch (not yet assigned to a worker).
  Future<List<JobRequest>> getAssignableJobs();

  /// Vehicle registry (type, plate, document expiry, assigned worker).
  Future<List<Vehicle>> getVehicles();
  Future<Vehicle> upsertVehicle(
    Vehicle vehicle, {
    required String idempotencyKey,
  });
  Future<Vehicle> assignVehicle(
    String vehicleId,
    String? workerId, {
    required String idempotencyKey,
  });
}

/// AI concierge (text + voice). The concierge structures a request via
/// server-side slot filling; the user confirms in the UI before anything is
/// published. Screens never talk to the model vendor directly.
///
/// The concierge holds NO publish capability (review M3.1): when the draft is
/// complete the server has already created the underlying draft [JobRequest]
/// (`ConciergeDraft.requestId`) and the publish card calls
/// [RequestRepository.publishRequest] like any other draft.
abstract interface class ConciergeRepository {
  Future<ConciergeConversation> startConversation({
    required String idempotencyKey,
  });

  /// Full message list, re-emitted whenever a message or the attached
  /// structured draft changes.
  Stream<List<ConciergeMessage>> watchMessages(String conversationId);

  /// Streams assistant reply chunks. The complete message — including any
  /// updated [ConciergeDraft] — is then observable via [watchMessages].
  Stream<String> sendMessage(
    String conversationId,
    String text, {
    required String idempotencyKey,
  });

  /// The caller's Ask Suskii allowance (`my_ai_usage`). Enforced on the
  /// server; a limit reached comes back from [sendMessage] as a reply that
  /// says so, never as an error.
  Future<AiUsage> getUsage();
}

abstract interface class CatalogRepository {
  /// The whole catalogue, including services no longer offered
  /// ([ServiceCategory.active] false), so past requests keep their names.
  /// A picker lists only the active ones.
  Future<List<ServiceCategory>> getCategories();
  Future<CountryPack> getCountryPack(String countryCode);

  /// Server-computed P25/P50/P75 price band for a category — an advisory
  /// hint next to the preferred-price field. Never used to set prices.
  ///
  /// Mirrors `get_price_band(category_id, urgency, city_id)`: returns null
  /// when the server has no basis at all for the category (no row — show no
  /// hint, never a zero band). Render [PriceBand.basis]: 'rules' is a
  /// suggestion, 'history' is trimmed quantiles over [PriceBand.sampleSize]
  /// real agreed prices.
  Future<PriceBand?> getPriceBand({
    required String categoryId,
    Urgency urgency = Urgency.standard,
    String? cityId,
  });

  /// Providers online near [at] (`nearby_providers`): a count and blurred
  /// areas, never a provider's position. [categoryId] narrows to one service.
  Future<NearbyProviders> getNearbyProviders({
    required GeoPoint at,
    String? categoryId,
  });
}

/// ---------------------------------------------------------------------------
/// Verification / KYC (milestone M2)
/// ---------------------------------------------------------------------------

class LivenessSession {
  const LivenessSession({required this.sessionId, required this.expiresAt});

  final String sessionId;
  final DateTime expiresAt;
}

class LivenessResult {
  const LivenessResult({required this.outcome, this.reasonKey});

  final IdentityCheckOutcome outcome;
  final String? reasonKey;
}

/// Vendor-neutral identity-verification adapter for ON-DEVICE capture only.
/// The Smile ID SDK (or alternative picked by spike S-05) plugs in behind
/// this; screens and repositories never talk to a vendor SDK directly.
///
/// Government-ID lookup is deliberately NOT here (review C.2): it is
/// server-side via `VerificationRepository.submitIdLookup`, which returns an
/// outcome + reason key only — the device must never become a
/// NIN → full-name lookup oracle.
abstract interface class IdentityVerificationAdapter {
  Future<LivenessSession> startLivenessSession();
  Future<LivenessResult> captureLiveness(String sessionId);
}

/// Customer facial-verification flow (phone OTP → consent → liveness + ID
/// lookup → result). All methods are action requests: the repository decides
/// outcomes and returns the new session state.
abstract interface class VerificationRepository {
  Future<VerificationSession?> getCustomerVerification();
  Stream<VerificationSession?> watchCustomerVerification();

  /// Records explicit consent for biometric processing (separate from
  /// criminal-record consent on the provider side).
  Future<VerificationSession> giveBiometricConsent({
    required String idempotencyKey,
  });

  /// Throws AppError(ERR_CONSENT_REQUIRED) when consent was not given.
  Future<VerificationSession> startFacialVerification({
    required String idempotencyKey,
  });

  /// Throws AppError(ERR_KYC_STEP_INVALID) when the session is not in a
  /// submittable state.
  Future<VerificationSession> submitIdLookup(
    String sessionId,
    String idType,
    String idNumber, {
    required String idempotencyKey,
  });
}

/// Provider KYC: onboarding, per-step submission, payout-account name match
/// and final submission for Verification Officer review.
abstract interface class ProviderKycRepository {
  Future<ProviderKycProfile> getKycProfile();
  Stream<ProviderKycProfile> watchKycProfile();
  Future<ProviderKycProfile> saveOnboarding(
    ProviderOnboardingInput input, {
    required String idempotencyKey,
  });

  /// The ID in one form (`submit_identity`): the kind, the number and the
  /// photo go on file together or not at all. Without a photo path the photo
  /// on file stays, which is how a refused number is sent again. The photo
  /// alone goes through [submitStep]. `idStateOf` says which of them it is.
  ///
  /// One key belongs to one filled form: hold an `IntentKey` and ask it for
  /// the key of [input]. A retry with the same form is then answered as the
  /// first time and nothing is sent twice, and a form with one other answer
  /// gets a key of its own, because the server refuses a key it knows with
  /// other contents (ERR_IDEMPOTENCY_KEY_REUSED).
  ///
  /// Throws AppError with
  ///  * ERR_INVALID_ARGUMENT for an answer that is not taken. `details` names
  ///    it: `id_type`, `issuing_country`, `id_number`, `photo_path` (a photo
  ///    is needed after all) and, while `kyc.id_details` is on, `first_name`,
  ///    `last_name` and `date_of_birth`;
  ///  * ERR_UPLOAD_NOT_FOUND when nothing was uploaded under the path;
  ///  * ERR_IDENTITY_ALREADY_REGISTERED when another account has the number;
  ///  * ERR_KYC_STEP_INVALID when the ID is approved, or its number is and
  ///    the form has another one, another kind or another name;
  ///  * ERR_RATE_LIMITED after ten forms in a day.
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  });

  /// [input] is typed per [kind]: IdPhotoInput (idDocumentCapture: the photo
  /// alone, for the number on file), IdDocumentInput (governmentId: the number
  /// alone; idDocumentCapture with its uploadRef), String liveness sessionId
  /// (providerFacial), PoliceClearanceInput, AddressInput, GuarantorInput,
  /// PayoutAccountInput, VehicleDocumentsInput, CredentialsInput. Throws
  /// AppError(ERR_KYC_STEP_INVALID) on a wrong input type or an illegal state
  /// transition.
  Future<ProviderKycProfile> submitStep(
    KycStepKind kind,
    Object input, {
    required String idempotencyKey,
  });

  /// Server-style account-name lookup against the verified identity.
  /// Read-only: does not mutate the profile.
  Future<PayoutAccountResult> resolvePayoutAccount(PayoutAccountInput input);

  /// Throws AppError(ERR_KYC_INCOMPLETE) unless every required step is
  /// verified or in review (vehicle documents are required only for
  /// motorized vehicles).
  Future<ProviderKycProfile> submitForReview({required String idempotencyKey});
}

/// ---------------------------------------------------------------------------
/// Voice concierge (milestone M3, OD-17)
/// ---------------------------------------------------------------------------

class VoiceSession {
  const VoiceSession({
    required this.sessionId,
    required this.conversationId,
    required this.language,
  });

  final String sessionId;
  final String conversationId;
  final String language;
}

class VoiceEvent {
  const VoiceEvent({required this.kind, this.state, this.text});

  final VoiceEventKind kind;

  /// Present on [VoiceEventKind.sessionState] events.
  final VoiceSessionState? state;

  /// Present on [VoiceEventKind.transcript] events.
  final String? text;
}

/// Vendor-neutral voice concierge adapter (Gemini Live / LiveKit arrive
/// later behind this). OD-17: per-language availability comes from the
/// bootstrap (`AppBootstrap.voiceLanguages`); adapters throw
/// AppError(ERR_UNSUPPORTED_LANGUAGE) for unavailable languages so the UI
/// falls back to the text concierge.
abstract interface class VoiceConciergeAdapter {
  Future<VoiceSession> startSession(String conversationId, {String language});

  /// Transcript, assistant-audio and session-state events for a session.
  Stream<VoiceEvent> events(String sessionId);

  /// Streams a microphone audio chunk. Stubbed until the vendor lands.
  Future<void> sendAudio(String sessionId, List<int> audioChunk);

  Future<void> endSession(String sessionId);
}

/// The private buckets the apps upload into. Each bucket's storage policy
/// enforces its path: the first folder is the request id for job-scoped
/// buckets and the uploader's own user id for the others.
enum UploadBucket {
  /// `job-proofs/<request id>/…` — the assigned provider only.
  jobProofs,

  /// `receipts/<request id>/…` — item-float receipts, assigned provider only.
  receipts,

  /// `chat-media/<request id>/…` — photos and voice notes in a job's chat.
  /// Either participant uploads while the chat is open; `send_message`
  /// refuses a file that is not in that job's folder.
  chatMedia,

  /// `kyc-docs/<user id>/…` — write-only for clients.
  kycDocuments,

  /// `request-media/<user id>/…` — photos attached to a request.
  requestMedia,

  /// `avatars/<user id>/…`.
  avatars,

  /// `meet-inbox/<user id>/<uuid>.<jpg|png|webp>` — Meet photos (and photo
  /// statuses) before the media worker strips and stores them. The storage
  /// policy accepts only a dashed lowercase UUID as the name, which
  /// [MediaUploadRepository.upload] mints when no `objectName` is given. At
  /// most `2 × (meet.photos.max + 1)` live files per person, abandoned ones
  /// included until the daily sweep: keep the returned path and, when only
  /// the filing RPC (`meet_submit_photo`, `meet_post_status`) failed, retry
  /// that call with the same path instead of uploading again.
  meetInbox,

  /// `meet-verify/<user id>/<verification id>.jpg` — one verification selfie,
  /// write-only, erased 30 days after review.
  meetVerify,
}

/// Uploads a file into a private bucket and returns the object path, which
/// the caller then files with the RPC that records it (`submit_proof`,
/// `submit_kyc_step`, …). Upload first, file second: the server refuses a
/// path with nothing behind it (ERR_UPLOAD_NOT_FOUND).
abstract interface class MediaUploadRepository {
  /// [requestId] is required for [UploadBucket.jobProofs],
  /// [UploadBucket.receipts] and [UploadBucket.chatMedia]. [contentType] must
  /// be one the bucket allows.
  /// [objectName] fixes the file name (without extension) where the policy
  /// requires one: a Meet verification selfie must be named after its
  /// verification id. Otherwise the name is random — a dashed UUID in the
  /// Meet buckets, whose policy accepts nothing else. A name, or a content
  /// type, the bucket's policy would refuse throws `ERR_INVALID_ARGUMENT`
  /// before anything is sent (meet-verify takes `image/jpeg` only).
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  });
}

/// Suskii Meet: social meet-ups. Visible to signed-in people in the host's
/// country who have not blocked each other; the attendee list only to the
/// host and the people going.
abstract interface class MeetupRepository {
  /// Upcoming meet-ups, soonest first. With [near], only those within
  /// [radiusKm] and with a distance on each.
  Future<List<Meetup>> listMeetups({
    GeoPoint? near,
    int radiusKm = 50,
    MeetupTopic? topic,
  });

  /// Hosted or joined, upcoming and from the last 30 days.
  Future<List<Meetup>> myMeetups();
  Future<Meetup> getMeetup(String meetupId);
  Future<String> createMeetup(
    MeetupDraft draft, {
    required String idempotencyKey,
  });

  /// Returns the number going. Throws ERR_MEETUP_FULL or ERR_MEETUP_CLOSED.
  Future<int> joinMeetup(String meetupId, {required String idempotencyKey});
  Future<bool> leaveMeetup(String meetupId);
  Future<void> cancelMeetup(String meetupId, {required String idempotencyKey});
  Future<List<MeetupAttendee>> attendees(String meetupId);

  /// Reports a meet-up and, unless [block] is false, blocks its host: their
  /// meet-ups leave the caller's lists and the caller's places go with them.
  /// Anybody who can see the meet-up may, in Meet or not; never the host.
  /// Throws ERR_MEETUP_NOT_FOUND or ERR_RATE_LIMITED.
  Future<MeetReportReceipt> reportMeetup(
    String meetupId, {
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  });
}
