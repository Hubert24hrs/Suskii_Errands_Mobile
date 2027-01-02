import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// Tunables for the mock layer: simulated latency, offline mode, and failure
/// injection — so every screen's loading/empty/error/offline states are
/// demoable without a backend.
class MockBehavior {
  MockBehavior({
    this.latency = const Duration(milliseconds: 450),
    this.offline = false,
    this.failNextCalls = 0,
    this.currentUserId = 'user-ada',
    this.failLiveness = false,
    this.kycReviewDelay = const Duration(seconds: 4),
  });

  Duration latency;

  /// When false, reverse geocoding answers `ERR_FEATURE_UNAVAILABLE`, as the
  /// `geocode` function does without its key.
  bool geocodingAvailable = true;

  /// Mirrors `customer_verification_required` (remote config, default off):
  /// verification is for service providers only unless a country turns it on.
  bool customerVerificationRequired = false;

  /// While true, what is sent under an idempotency key is done and the answer
  /// is lost on the way back.
  bool answersLost = false;
  bool offline;
  int failNextCalls;
  String currentUserId;

  /// When true, liveness capture fails with a localizable reason key —
  /// demos the verification-failure path.
  bool failLiveness;

  /// Simulated review time before a submitted KYC step or verification
  /// session flips from in-review to its outcome.
  Duration kycReviewDelay;

  /// The server's switch `kyc.id_details`: the ID form asks for the name and
  /// the birth date as printed on the ID.
  bool idDetailsAsked = false;

  /// When true, the server does what the next keyed call asks and its answer
  /// is lost on the way, so the app sees a network error. The same call with
  /// the same key is then answered as if nothing had happened.
  bool loseNextAnswer = false;

  /// Skew of the simulated server clock vs the device clock (bootstrap
  /// `serverTime`). Non-zero by default to prove the ServerClock mechanism.
  Duration serverClockSkew = const Duration(seconds: 7);

  /// Overrides per-category offer TTL (tests use a short value so expiry is
  /// observable fast). Null → use the category's `offerTtlSeconds`.
  Duration? offerTtlOverride;

  /// Simulated gateway delay before an initialized payment confirms via the
  /// (mocked) webhook + server-side verify.
  Duration paymentConfirmDelay = const Duration(seconds: 3);

  /// When true, the next initialized payment confirms as FAILED (gateway
  /// decline) instead of HELD — demos the payment-failure path.
  bool failNextPayment = false;

  /// When true, the next initialized payment runs out of time instead of
  /// confirming.
  bool expireNextPayment = false;

  /// When true, no agreed errand can be paid, and money that arrives from an
  /// open payment goes back: the provider may not work any more.
  bool providerMayNotWork = false;

  /// How the next simulated payment fails, or null when it goes through.
  String? takePaymentFailure() {
    if (providerMayNotWork) return providerUnavailableKey;
    if (expireNextPayment) {
      expireNextPayment = false;
      return paymentTtlExpiredKey;
    }
    if (failNextPayment) {
      failNextPayment = false;
      return 'paymentDeclined';
    }
    return null;
  }

  /// When true, the next `updatePassword` fails after the reset code has
  /// signed the person in: demos the new password not being saved.
  bool failNextPasswordUpdate = false;

  /// Simulated ops-review delay before an open/in-review dispute resolves
  /// with a partial refund (M5 dispute-center demo).
  Duration disputeResolveDelay = const Duration(seconds: 5);

  /// Simulated delay before the AI first-line triage replies to a new
  /// support-ticket message.
  Duration supportTriageDelay = const Duration(seconds: 2);

  Future<void> gate() async {
    await Future<void>.delayed(latency);
    if (offline) {
      throw const AppError(ErrorCodes.network);
    }
    if (failNextCalls > 0) {
      failNextCalls--;
      throw const AppError(ErrorCodes.unknown);
    }
  }
}
