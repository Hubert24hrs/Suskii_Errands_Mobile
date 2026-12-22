import 'package:suskii_domain/suskii_domain.dart';

/// Switches the server turns on per person (`get_bootstrap`'s
/// `feature_flags`). A flag the server does not send is off, so a feature
/// behind one stays hidden on a backend that has never heard of it.
extension FeatureSwitches on AppBootstrap {
  /// Promo codes: the Promos page on the profile and the code box on the
  /// payment page. Off until Suskii runs a promotion (owner, 2026-12-15).
  bool get promosOn => featureFlags['promos'] ?? false;

  /// The Referrals page on the profile, and the invite card on Meet's Events
  /// page, which shows the same code. Off while no reward is paid (ADR-0054
  /// decision 6) and no app can take a friend's code: a code to share that
  /// nobody can enter is a promise the app cannot keep.
  bool get referralsOn => featureFlags['referrals'] ?? false;

  /// The Share live trip buttons on the tracking screen and the SOS sheet.
  /// Off until the server knows the page a link opens (`/en/trip` on the
  /// website): it hands back no link before then, so the button could only say
  /// the feature is not available (RB-08, 20261220170000).
  bool get tripShareOn => featureFlags['trip_share'] ?? false;
}
