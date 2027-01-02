/// Stable error codes. Placeholder set until Claude Code publishes the official
/// error-code contract; the UI maps code → localization key, never raw text.
abstract final class ErrorCodes {
  static const String network = 'ERR_NETWORK';
  static const String unknown = 'ERR_UNKNOWN';
  static const String forceUpdateRequired = 'ERR_FORCE_UPDATE_REQUIRED';

  /// Wire value is `ERR_COUNTRY_NOT_SUPPORTED`: contracts 1.0.0-preview.1 replaced the app's
  /// own country-disabled name with the server's, which is the one that arrives.
  static const String countryDisabled = 'ERR_COUNTRY_NOT_SUPPORTED';
  static const String unauthenticated = 'ERR_UNAUTHENTICATED';
  static const String permissionDenied = 'ERR_PERMISSION_DENIED';
  static const String idempotencyKeyReused = 'ERR_IDEMPOTENCY_KEY_REUSED';

  /// The key has fewer than 16 or more than 128 characters.
  static const String idempotencyKeyInvalid = 'ERR_IDEMPOTENCY_KEY_INVALID';
  static const String profileNotFound = 'ERR_PROFILE_NOT_FOUND';

  // Mode / provider
  static const String providerNotVerified = 'ERR_PROVIDER_NOT_VERIFIED';
  static const String providerBusyAsCustomer = 'ERR_PROVIDER_BUSY_AS_CUSTOMER';
  static const String kycExpired = 'ERR_KYC_EXPIRED';
  static const String selfieCheckRequired = 'ERR_SELFIE_CHECK_REQUIRED';

  // Marketplace
  static const String requestNotFound = 'ERR_REQUEST_NOT_FOUND';
  static const String offerExpired = 'ERR_OFFER_EXPIRED';
  static const String offerRoundsExhausted = 'ERR_OFFER_ROUNDS_EXHAUSTED';
  static const String offerNotActive = 'ERR_OFFER_NOT_ACTIVE';
  static const String offerNotYourTurn = 'ERR_OFFER_NOT_YOUR_TURN';

  /// The customer is already negotiating with another provider (2026-12-10).
  static const String pickActive = 'ERR_PICK_ACTIVE';

  /// The customer picked another provider; this request is on hold.
  static const String requestOnHold = 'ERR_REQUEST_ON_HOLD';
  static const String selfDealingBlocked = 'ERR_SELF_DEALING_BLOCKED';
  static const String jobNotCancellable = 'ERR_JOB_NOT_CANCELLABLE';

  /// An errand is done in the country of the account. Its pickup or its
  /// drop-off is not there, so it was not posted.
  static const String placeOutsideCountry = 'ERR_PLACE_OUTSIDE_COUNTRY';

  /// Wire value is `ERR_ILLEGAL_TRANSITION`: the server raises that for every
  /// "not in a state where this is allowed" case, and two names for one rule is drift.
  static const String invalidState = 'ERR_ILLEGAL_TRANSITION';

  // Dispute evidence (2026-12-19). The window is per side and can be
  // reopened by an officer's question; the limit is per side per dispute.
  static const String disputeNotFound = 'ERR_DISPUTE_NOT_FOUND';
  static const String evidenceWindowClosed = 'ERR_EVIDENCE_WINDOW_CLOSED';
  static const String evidenceLimitReached = 'ERR_EVIDENCE_LIMIT_REACHED';
  static const String evidenceNotUploaded = 'ERR_EVIDENCE_NOT_UPLOADED';
  static const String callInProgress = 'ERR_CALL_IN_PROGRESS';

  /// The phone refused the app the microphone, so a call could not begin. Only
  /// this phone knows, the server never says it.
  static const String microphoneUnavailable = 'ERR_MICROPHONE_UNAVAILABLE';

  /// Completion was attempted without the required proof-of-execution
  /// (category proof requirements unmet, or the delivery PIN not yet
  /// verified for a job with a destination).
  static const String proofRequired = 'ERR_PROOF_REQUIRED';
  static const String uploadNotFound = 'ERR_UPLOAD_NOT_FOUND';
  static const String notAtPickup = 'ERR_NOT_AT_PICKUP';
  static const String invalidArgument = 'ERR_INVALID_ARGUMENT';

  /// Handover-PIN attempt limit reached. Terminal for that PIN: stop asking
  /// and route to support (verify_pin returns wrong-PIN results WITHOUT
  /// raising precisely so this limit cannot be rolled back).
  static const String pinAttemptsExceeded = 'ERR_PIN_ATTEMPTS_EXCEEDED';

  // Money
  static const String paymentFailed = 'ERR_PAYMENT_FAILED';
  static const String paymentTtlExpired = 'ERR_PAYMENT_TTL_EXPIRED';
  static const String insufficientBalance = 'ERR_INSUFFICIENT_BALANCE';
  static const String withdrawalBelowMinimum = 'ERR_WITHDRAWAL_BELOW_MINIMUM';
  static const String payoutAccountNotFound = 'ERR_PAYOUT_ACCOUNT_NOT_FOUND';
  static const String paymentNotFound = 'ERR_PAYMENT_NOT_FOUND';

  /// Generic server throttle (`add_payout_account`: five live accounts,
  /// three new ones a day).
  static const String rateLimited = 'ERR_RATE_LIMITED';

  // Verification
  static const String otpInvalid = 'ERR_OTP_INVALID';
  static const String otpRateLimited = 'ERR_OTP_RATE_LIMITED';

  /// Email and password sign-in (2026-12-01). A wrong password and an email
  /// with no account are the same answer, so a sign-in never says which.
  static const String invalidCredentials = 'ERR_INVALID_CREDENTIALS';
  static const String emailNotConfirmed = 'ERR_EMAIL_NOT_CONFIRMED';
  static const String weakPassword = 'ERR_WEAK_PASSWORD';

  /// A new password that is the one the account already has.
  static const String samePassword = 'ERR_SAME_PASSWORD';

  /// The sign-in service could not hand an email to the mail service, which
  /// happens once the day's emails are used up: nothing the person can fix.
  static const String emailNotSent = 'ERR_EMAIL_NOT_SENT';

  /// The account signs in with an authenticator as well, which only staff
  /// do, and the app does not ask for its code.
  static const String secondFactorRequired = 'ERR_SECOND_FACTOR_REQUIRED';
  static const String verificationFailed = 'ERR_VERIFICATION_FAILED';
  static const String verificationRequired = 'ERR_VERIFICATION_REQUIRED';
  static const String countryNotSet = 'ERR_COUNTRY_NOT_SET';
  static const String countryAlreadySet = 'ERR_COUNTRY_ALREADY_SET';
  static const String countryChangeBlocked = 'ERR_COUNTRY_CHANGE_BLOCKED';
  static const String meetupNotFound = 'ERR_MEETUP_NOT_FOUND';
  static const String meetupFull = 'ERR_MEETUP_FULL';
  static const String meetupClosed = 'ERR_MEETUP_CLOSED';
  static const String meetupLimitReached = 'ERR_MEETUP_LIMIT_REACHED';
  static const String meetupTimeInvalid = 'ERR_MEETUP_TIME_INVALID';
  static const String consentRequired = 'ERR_CONSENT_REQUIRED';
  static const String verificationRejected = 'ERR_VERIFICATION_REJECTED';
  static const String kycStepInvalid = 'ERR_KYC_STEP_INVALID';
  static const String kycIncomplete = 'ERR_KYC_INCOMPLETE';

  /// The ID number is on file for another account.
  static const String identityAlreadyRegistered =
      'ERR_IDENTITY_ALREADY_REGISTERED';

  // Features
  static const String featureUnavailable = 'ERR_FEATURE_UNAVAILABLE';

  /// `meet-subscription`: the server has no store (RevenueCat) configured.
  static const String subscriptionsUnavailable =
      'ERR_SUBSCRIPTIONS_UNAVAILABLE';
  static const String unsupportedLanguage = 'ERR_UNSUPPORTED_LANGUAGE';
  static const String promoInvalid = 'ERR_PROMO_INVALID';

  // `claim_referral_code`: somebody has one referrer, for good, and only
  // from before their first errand or job.
  static const String referralCodeNotFound = 'ERR_REFERRAL_CODE_NOT_FOUND';
  static const String referralAlreadyAttributed =
      'ERR_REFERRAL_ALREADY_ATTRIBUTED';
  static const String referralSelf = 'ERR_REFERRAL_SELF';
  static const String referralTooLate = 'ERR_REFERRAL_TOO_LATE';

  // Suskii Meet v5 (M1). `contracts/v1/error-codes/codes.json`.
  static const String meetEligibilityRequired = 'ERR_MEET_ELIGIBILITY_REQUIRED';

  /// Never raised by the server: the app produces it from `meet_check_in`'s
  /// `{status: 'refused'}` (the refusal is returned so its record survives).
  static const String meetUnderAge = 'ERR_MEET_UNDER_AGE';
  static const String meetUnavailable = 'ERR_MEET_UNAVAILABLE';
  static const String meetAgeAlreadySet = 'ERR_MEET_AGE_ALREADY_SET';
  static const String meetGuidelinesOutdated = 'ERR_MEET_GUIDELINES_OUTDATED';
  static const String meetSuspended = 'ERR_MEET_SUSPENDED';
  static const String meetRestricted = 'ERR_MEET_RESTRICTED';
  static const String meetRateLimited = 'ERR_MEET_RATE_LIMITED';
  static const String meetDailyLimit = 'ERR_MEET_DAILY_LIMIT';

  /// Tag along: gone, hidden and not theirs to see are one answer.
  static const String meetTagAlongNotFound = 'ERR_MEET_TAG_ALONG_NOT_FOUND';
  static const String meetTagAlongClosed = 'ERR_MEET_TAG_ALONG_CLOSED';
  static const String meetTagAlongLimit = 'ERR_MEET_TAG_ALONG_LIMIT';
  static const String meetTagAlongTimeInvalid =
      'ERR_MEET_TAG_ALONG_TIME_INVALID';

  /// Covers blocked, paused, held, suspended, far and missing alike. Never
  /// explain which: there is no oracle.
  static const String meetProfileNotFound = 'ERR_MEET_PROFILE_NOT_FOUND';
  static const String meetProfileIncomplete = 'ERR_MEET_PROFILE_INCOMPLETE';
  static const String meetPhotoLimit = 'ERR_MEET_PHOTO_LIMIT';
  static const String meetPhotoNotFound = 'ERR_MEET_PHOTO_NOT_FOUND';
  static const String meetContactNotAllowed = 'ERR_MEET_CONTACT_NOT_ALLOWED';
  static const String meetSolicitationNotAllowed =
      'ERR_MEET_SOLICITATION_NOT_ALLOWED';
  static const String meetMatchNotFound = 'ERR_MEET_MATCH_NOT_FOUND';
  static const String meetConversationNotFound =
      'ERR_MEET_CONVERSATION_NOT_FOUND';
  static const String meetConversationClosed = 'ERR_MEET_CONVERSATION_CLOSED';
  static const String meetStatusNotFound = 'ERR_MEET_STATUS_NOT_FOUND';
  static const String meetStatusLimit = 'ERR_MEET_STATUS_LIMIT';
  static const String meetVerificationRequired =
      'ERR_MEET_VERIFICATION_REQUIRED';
  static const String meetVerificationNotFound =
      'ERR_MEET_VERIFICATION_NOT_FOUND';
  static const String meetCardRequired = 'ERR_MEET_CARD_REQUIRED';
  static const String meetRoundNotFound = 'ERR_MEET_ROUND_NOT_FOUND';
  static const String meetRoundClosed = 'ERR_MEET_ROUND_CLOSED';

  /// A tier perk is needed (ADR-0036). [AppError.details] names the perk,
  /// so the paywall opens on the tier that carries it.
  static const String meetPerkRequired = 'ERR_MEET_PERK_REQUIRED';
  static const String meetNothingToRewind = 'ERR_MEET_NOTHING_TO_REWIND';
  static const String meetBoostUnavailable = 'ERR_MEET_BOOST_UNAVAILABLE';
  static const String meetReachNotFound = 'ERR_MEET_REACH_NOT_FOUND';

  /// Staff only (the console); listed so every M1 code has a constant.
  static const String meetReportNotFound = 'ERR_MEET_REPORT_NOT_FOUND';
  static const String meetSuspensionNotFound = 'ERR_MEET_SUSPENSION_NOT_FOUND';
  static const String meetNotReady = 'ERR_MEET_NOT_READY';
  static const String contentNotAllowed = 'ERR_CONTENT_NOT_ALLOWED';
  static const String locationUnavailable = 'ERR_LOCATION_UNAVAILABLE';
}

/// Error type surfaced to the app. [messageKey] is a localization key.
class AppError implements Exception {
  const AppError(this.code, {this.messageKey, this.details});

  final String code;
  final String? messageKey;
  final Object? details;

  @override
  String toString() => 'AppError($code)';
}
