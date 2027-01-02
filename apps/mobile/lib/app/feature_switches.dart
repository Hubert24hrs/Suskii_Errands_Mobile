import 'package:suskii_domain/suskii_domain.dart';

/// Switches the server turns on per person (`get_bootstrap`'s
/// `feature_flags`). A flag the server does not send is off, so a feature
/// behind one stays hidden on a backend that has never heard of it.
extension FeatureSwitches on AppBootstrap {
  /// Promo codes: the Promos page on the profile and the code box on the
  /// payment page. Off until Suskii runs a promotion (owner, 2026-12-15).
  bool get promosOn => featureFlags['promos'] ?? false;

  /// Referral codes: the Referrals page on the profile, a friend's code at
  /// sign up, and the invite card on Meet's Events page. On without a reward
  /// (ADR-0054 decision 6, owner 2026-12-22), so no text behind it may
  /// promise one.
  bool get referralsOn => featureFlags['referrals'] ?? false;

  /// Ask Suskii: the card on the customer's home, the button on the offers
  /// page and the conversation itself. While it is off the server refuses to
  /// start a conversation, so every way in could only end in "not available
  /// yet" (C8).
  bool get askSuskiiOn => featureFlags['concierge.text'] ?? false;

  /// The Share live trip buttons on the tracking screen and the SOS sheet.
  /// Off until the server knows the page a link opens (`/en/trip` on the
  /// website): it hands back no link before then, so the button could only say
  /// the feature is not available (RB-08, 20261220170000).
  bool get tripShareOn => featureFlags['trip_share'] ?? false;

  /// The name and the birth date as printed on the ID, beside its number in
  /// the ID form. While it is off the form does not ask for them, and the
  /// server keeps nothing that is sent for them (ADR-0070).
  bool get idDetailsOn => featureFlags['kyc.id_details'] ?? false;
}
