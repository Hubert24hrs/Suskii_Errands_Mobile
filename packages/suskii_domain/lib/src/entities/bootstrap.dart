import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums.dart';
import '../money.dart';
import 'catalog.dart';
import 'user.dart';

part 'bootstrap.freezed.dart';
part 'bootstrap.g.dart';

/// Compact summary of an in-flight job, shown as a banner across both modes.
@freezed
abstract class ActiveJobBanner with _$ActiveJobBanner {
  const factory ActiveJobBanner({
    required String jobId,
    required JobStatus status,
    required String otherPartyName,
    required String categoryLabelKey,
    Money? agreedPrice,
  }) = _ActiveJobBanner;

  factory ActiveJobBanner.fromJson(Map<String, dynamic> json) =>
      _$ActiveJobBannerFromJson(json);
}

@freezed
abstract class DocumentExpiryWarning with _$DocumentExpiryWarning {
  const factory DocumentExpiryWarning({
    required String documentTypeKey,
    required int daysRemaining,
  }) = _DocumentExpiryWarning;

  factory DocumentExpiryWarning.fromJson(Map<String, dynamic> json) =>
      _$DocumentExpiryWarningFromJson(json);
}

@freezed
abstract class ProviderHomeSummary with _$ProviderHomeSummary {
  const factory ProviderHomeSummary({
    required bool online,
    required VerificationStatus verificationStatus,
    required Money todayEarnings,
    required int completedToday,
    required int nearbyOpenRequests,
    required List<DocumentExpiryWarning> documentWarnings,
  }) = _ProviderHomeSummary;

  factory ProviderHomeSummary.fromJson(Map<String, dynamic> json) =>
      _$ProviderHomeSummaryFromJson(json);
}

/// Everything the app shell needs on cold start.
@freezed
abstract class AppBootstrap with _$AppBootstrap {
  const factory AppBootstrap({
    required CountryPack countryPack,
    required Map<String, bool> featureFlags,

    /// Per-language voice-concierge availability, mirroring the backend's
    /// `remote_config.voice_languages`. Absent/false means voice is not
    /// offered for that language.
    required Map<String, bool> voiceLanguages,
    required String minSupportedAppVersion,
    required int unreadNotifications,

    /// Server clock (UTC) at response time. Feed it to `ServerClock.sync`
    /// so countdowns render against server time, not the device clock.
    required DateTime serverTime,
    AppUser? user,
    ActiveJobBanner? activeJobBanner,

    /// When the signed-in account is scheduled for deletion (grace period
    /// running), the date erasure happens; null otherwise.
    DateTime? accountDeletionScheduledFor,

    /// The country the phone asked for (ISO 3166-1 alpha-2), when Suskii is
    /// not open there and the account, if there is one, has no country of its
    /// own. [countryPack] is then the first open country's.
    String? closedCountry,

    /// Where Suskii is open, by country code. Empty when the server did not
    /// say.
    @Default(<String>[]) List<String> openCountries,

    /// `remote_config.float_auto_approve_hours`: a goods receipt nobody
    /// approves is approved this long after the provider marks the job
    /// complete.
    @Default(24) int floatAutoApproveHours,

    /// `remote_config.float_top_up_max_bps`: a goods top-up may ask for at
    /// most this share of the float above it (`request_float_top_up`).
    @Default(10000) int floatTopUpMaxBps,
  }) = _AppBootstrap;

  factory AppBootstrap.fromJson(Map<String, dynamic> json) =>
      _$AppBootstrapFromJson(json);
}
