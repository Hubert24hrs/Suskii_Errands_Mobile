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
}
