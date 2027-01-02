import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Maps a stable error code to its localized message. Never show raw
/// exception text to users.
///
/// Every client-facing code in `contracts/v1/error-codes/codes.json` has a
/// message: the ones a person can act on have their own, and the rest fall
/// into a family (not found, invalid input, try again) rather than into
/// "Something went wrong" (audit 2026-09-27 Y.12).
String localizedError(AppLocalizations l10n, Object error) {
  if (error is! AppError) return l10n.errUnknown;
  final code = error.code;
  return _specific(l10n, code) ?? _family(l10n, code);
}

/// [error] after an ID number was sent. The server refuses one that cannot
/// be right with the code of any malformed request, which says nothing about
/// the number.
String idNumberError(AppLocalizations l10n, Object error) =>
    error is AppError && error.code == ErrorCodes.invalidArgument
    ? l10n.errIdNumberRefused
    : localizedError(l10n, error);

String? _specific(AppLocalizations l10n, String code) => switch (code) {
  ErrorCodes.network => l10n.errNetwork,
  ErrorCodes.forceUpdateRequired => l10n.errForceUpdateRequired,
  ErrorCodes.countryDisabled ||
  'ERR_COUNTRY_PACK_INCOMPLETE' => l10n.errCountryDisabled,
  'ERR_COUNTRY_CHANGE_BLOCKED' => l10n.errCountryChangeBlocked,
  ErrorCodes.unauthenticated ||
  'ERR_SESSION_NOT_FOUND' => l10n.errUnauthenticated,
  ErrorCodes.permissionDenied => l10n.errPermissionDenied,
  ErrorCodes.providerNotVerified => l10n.errProviderNotVerified,
  ErrorCodes.providerBusyAsCustomer => l10n.errProviderBusyAsCustomer,
  ErrorCodes.kycExpired => l10n.errKycExpired,
  ErrorCodes.selfieCheckRequired => l10n.errSelfieCheckRequired,
  ErrorCodes.requestNotFound => l10n.errRequestNotFound,
  ErrorCodes.offerExpired => l10n.errOfferExpired,
  ErrorCodes.offerRoundsExhausted => l10n.errOfferRoundsExhausted,
  ErrorCodes.selfDealingBlocked => l10n.errSelfDealingBlocked,
  ErrorCodes.jobNotCancellable => l10n.errJobNotCancellable,
  ErrorCodes.paymentFailed => l10n.errPaymentFailed,
  ErrorCodes.paymentTtlExpired => l10n.errPaymentTtlExpired,
  ErrorCodes.insufficientBalance => l10n.errInsufficientBalance,
  ErrorCodes.withdrawalBelowMinimum => l10n.errWithdrawalBelowMinimum,
  ErrorCodes.pinAttemptsExceeded => l10n.errPinAttemptsExceeded,
  ErrorCodes.otpInvalid => l10n.errOtpInvalid,
  ErrorCodes.otpRateLimited || ErrorCodes.rateLimited => l10n.errOtpRateLimited,
  ErrorCodes.invalidCredentials => l10n.errInvalidCredentials,
  ErrorCodes.emailNotConfirmed => l10n.errEmailNotConfirmed,
  ErrorCodes.weakPassword => l10n.errWeakPassword,
  ErrorCodes.samePassword => l10n.errSamePassword,
  ErrorCodes.emailNotSent => l10n.errEmailNotSent,
  ErrorCodes.microphoneUnavailable => l10n.errMicrophoneUnavailable,
  ErrorCodes.secondFactorRequired => l10n.errStaffPassword,
  ErrorCodes.verificationFailed => l10n.errVerificationFailed,
  ErrorCodes.featureUnavailable => l10n.errFeatureUnavailable,
  ErrorCodes.meetupFull => l10n.errMeetupFull,
  ErrorCodes.meetupClosed => l10n.errMeetupClosed,
  ErrorCodes.meetupLimitReached => l10n.errMeetupLimit,
  ErrorCodes.meetupTimeInvalid => l10n.errMeetupTime,
  ErrorCodes.meetEligibilityRequired => l10n.errMeetEligibilityRequired,
  ErrorCodes.meetPerkRequired => l10n.errMeetPerkRequired,
  ErrorCodes.meetNothingToRewind => l10n.errMeetNothingToRewind,
  ErrorCodes.meetBoostUnavailable => l10n.errMeetBoostUnavailable,
  ErrorCodes.meetReachNotFound => l10n.errMeetReachNotFound,
  ErrorCodes.meetUnderAge => l10n.errMeetUnderAge,
  ErrorCodes.meetUnavailable => l10n.errMeetUnavailable,
  ErrorCodes.meetAgeAlreadySet => l10n.errMeetAgeAlreadySet,
  ErrorCodes.meetGuidelinesOutdated => l10n.errMeetGuidelinesOutdated,
  ErrorCodes.meetSuspended => l10n.errMeetSuspended,
  ErrorCodes.meetRestricted => l10n.errMeetRestricted,
  ErrorCodes.meetRateLimited => l10n.errMeetRateLimited,
  ErrorCodes.meetDailyLimit => l10n.errMeetDailyLimit,
  ErrorCodes.meetTagAlongNotFound => l10n.errMeetTagAlongNotFound,
  ErrorCodes.meetTagAlongClosed => l10n.errMeetTagAlongClosed,
  ErrorCodes.meetTagAlongLimit => l10n.errMeetTagAlongLimit,
  ErrorCodes.meetTagAlongTimeInvalid => l10n.errMeetTagAlongTimeInvalid,
  ErrorCodes.meetProfileNotFound => l10n.errMeetProfileNotFound,
  ErrorCodes.meetProfileIncomplete => l10n.errMeetProfileIncomplete,
  ErrorCodes.meetPhotoLimit => l10n.errMeetPhotoLimit,
  ErrorCodes.meetPhotoNotFound => l10n.errMeetPhotoNotFound,
  ErrorCodes.meetContactNotAllowed => l10n.errMeetContactNotAllowed,
  ErrorCodes.meetSolicitationNotAllowed => l10n.errMeetSolicitationNotAllowed,
  ErrorCodes.meetMatchNotFound => l10n.errMeetMatchNotFound,
  ErrorCodes.meetConversationNotFound => l10n.errMeetConversationNotFound,
  ErrorCodes.meetConversationClosed => l10n.errMeetConversationClosed,
  ErrorCodes.meetStatusNotFound => l10n.errMeetStatusNotFound,
  ErrorCodes.meetStatusLimit => l10n.errMeetStatusLimit,
  ErrorCodes.meetVerificationRequired => l10n.errMeetVerificationRequired,
  ErrorCodes.meetVerificationNotFound => l10n.errMeetVerificationNotFound,
  ErrorCodes.meetCardRequired => l10n.errMeetCardRequired,
  ErrorCodes.meetRoundNotFound => l10n.errMeetRoundNotFound,
  ErrorCodes.meetRoundClosed => l10n.errMeetRoundClosed,
  ErrorCodes.meetNotReady => l10n.errMeetNotReady,
  ErrorCodes.countryNotSet => l10n.errCountryNotSet,
  ErrorCodes.countryAlreadySet => l10n.errCountryAlreadySet,
  ErrorCodes.consentRequired => l10n.errConsentRequired,
  ErrorCodes.verificationRejected => l10n.errVerificationRejected,
  ErrorCodes.kycStepInvalid => l10n.errKycStepInvalid,
  ErrorCodes.kycIncomplete => l10n.errKycIncomplete,
  ErrorCodes.verificationRequired => l10n.errVerificationRequired,
  ErrorCodes.idempotencyKeyReused => l10n.errIdempotencyKeyReused,
  ErrorCodes.unsupportedLanguage ||
  'ERR_LANGUAGE_NOT_SUPPORTED' => l10n.errUnsupportedLanguage,
  ErrorCodes.invalidState => l10n.errInvalidState,
  ErrorCodes.proofRequired => l10n.errProofRequired,
  ErrorCodes.uploadNotFound => l10n.errUploadMissing,
  ErrorCodes.callInProgress => l10n.errCallInProgress,
  ErrorCodes.promoInvalid => l10n.errPromoInvalid,
  ErrorCodes.payoutAccountNotFound => l10n.errPayoutAccountMissing,
  'ERR_PAYOUT_ACCOUNT_ON_HOLD' => l10n.errPayoutAccountOnHold,
  'ERR_REAUTH_REQUIRED' => l10n.errReauthRequired,
  'ERR_OFFER_NOT_ACTIVE' => l10n.errOfferNotActive,
  'ERR_OFFER_NOT_YOUR_TURN' => l10n.errOfferNotYourTurn,
  ErrorCodes.pickActive => l10n.errPickActive,
  ErrorCodes.requestOnHold => l10n.errRequestOnHold,
  'ERR_OFFER_ALREADY_PENDING' => l10n.errOfferAlreadyPending,
  'ERR_PRICE_OUT_OF_RANGE' => l10n.errPriceOutOfRange,
  ErrorCodes.placeOutsideCountry => l10n.errPlaceOutsideCountry,
  'ERR_LOCATION_UNAVAILABLE' => l10n.errLocationUnavailable,
  ErrorCodes.notAtPickup => l10n.errNotAtPickup,
  'ERR_RATING_WINDOW_CLOSED' => l10n.errRatingWindowClosed,
  'ERR_CHAT_CLOSED' => l10n.errChatClosed,
  'ERR_BLOCKED' => l10n.errBlocked,
  'ERR_VEHICLE_NOT_ALLOWED_IN_ZONE' => l10n.errVehicleNotAllowed,
  'ERR_PROVIDER_SUSPENDED' => l10n.errProviderSuspended,
  'ERR_IDENTITY_ALREADY_REGISTERED' => l10n.errIdentityAlreadyRegistered,
  'ERR_TRUSTED_CONTACT_LIMIT' => l10n.errTrustedContactLimit,
  'ERR_NO_ITEM_FLOAT' => l10n.errNoItemFloat,
  ErrorCodes.referralCodeNotFound => l10n.errReferralCodeNotFound,
  ErrorCodes.referralAlreadyAttributed => l10n.errReferralAlreadyAttributed,
  ErrorCodes.referralSelf => l10n.errReferralSelf,
  ErrorCodes.referralTooLate => l10n.errReferralTooLate,
  'ERR_DISPUTE_ALREADY_OPEN' => l10n.errDisputeAlreadyOpen,
  'ERR_DISPUTE_WINDOW_CLOSED' => l10n.errDisputeWindowClosed,
  ErrorCodes.disputeNotFound => l10n.errDisputeNotFound,
  ErrorCodes.evidenceWindowClosed => l10n.errEvidenceWindowClosed,
  ErrorCodes.evidenceLimitReached => l10n.errEvidenceLimitReached,
  ErrorCodes.evidenceNotUploaded => l10n.errEvidenceNotUploaded,
  'ERR_CONTENT_NOT_ALLOWED' => l10n.errContentNotAllowed,
  'ERR_CALL_WINDOW_CLOSED' => l10n.errCallWindowClosed,
  'ERR_PSTN_UNAVAILABLE' => l10n.errPstnUnavailable,
  'ERR_TICKET_CLOSED' => l10n.errTicketClosed,
  'ERR_ORG_ROLE_REQUIRED' => l10n.errOrgRoleRequired,
  'ERR_ORG_NOT_FOUND' || 'ERR_ORGANIZATION_NOT_FOUND' => l10n.errOrgNotFound,
  'ERR_ORGANIZATION_NOT_VERIFIED' => l10n.errOrganizationNotVerified,
  'ERR_ALREADY_IN_ORGANIZATION' => l10n.errAlreadyInOrganization,
  'ERR_ORGANIZATION_SUSPENDED' => l10n.errOrganizationSuspended,
  'ERR_ORGANIZATION_COUNTRY_MISMATCH' => l10n.errOrganizationCountryMismatch,
  'ERR_ORGANIZATION_ALREADY_REGISTERED' =>
    l10n.errOrganizationAlreadyRegistered,
  'ERR_WORKER_NOT_ELIGIBLE' => l10n.errWorkerNotEligible,
  'ERR_SAVED_PLACE_LIMIT' => l10n.errSavedPlaceLimit,
  'ERR_FLOAT_TOP_UP_EXISTS' => l10n.errFloatTopUpExists,
  'ERR_FLOAT_TOP_UP_TOO_LARGE' => l10n.errFloatTopUpTooLarge,
  'ERR_FLOAT_TOP_UP_NOT_FOUND' => l10n.errFloatTopUpNotFound,
  // Only `release_item_float` raises it to an app: a receipt that no longer
  // fits the goods money held for it, which a person has to untangle.
  'ERR_INVALID_AMOUNT' => l10n.errFloatAmountInvalid,
  ErrorCodes.subscriptionsUnavailable => l10n.meetVipUnavailable,
  _ => null,
};

String _family(AppLocalizations l10n, String code) {
  if (code.endsWith('_NOT_FOUND')) return l10n.errNotFound;
  return switch (code) {
    ErrorCodes.invalidArgument ||
    'ERR_METHOD_NOT_ALLOWED' ||
    'ERR_IDEMPOTENCY_KEY_INVALID' ||
    'ERR_INTEGRITY_NONCE_INVALID' => l10n.errInvalidInput,
    'ERR_INTERNAL' || 'ERR_IDEMPOTENCY_IN_PROGRESS' => l10n.errTryAgain,
    _ => l10n.errUnknown,
  };
}
