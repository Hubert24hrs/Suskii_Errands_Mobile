import 'dart:convert';

/// Build flavors. Selected with `--dart-define-from-file=config/env/<f>.json`.
enum AppFlavor { dev, staging, prod }

/// Compile-time app configuration. Only public values (anon key, URLs) may
/// ever appear here — never a service role key or any other secret.
class AppConfig {
  const AppConfig({
    required this.flavor,
    required this.supabaseUrl,
    required this.supabaseAnonKey,
    required this.aiServiceBaseUrl,
    required this.sentryDsn,
    required this.privacyPolicyUrl,
    required this.termsUrl,
    required this.supportEmail,
    required this.googleWebClientId,
    required this.googleIosClientId,
    required this.googleMapsApiKey,
    required this.firebaseApiKey,
    required this.firebaseAppId,
    required this.firebaseMessagingSenderId,
    required this.firebaseProjectId,
    required this.revenueCatAndroidKey,
    required this.revenueCatIosKey,
    this.publicSiteOrigin = defaultPublicSiteOrigin,
  });

  /// The public website: suskiierrand.com, whose pages explain what the app
  /// does to somebody who does not have it yet.
  static const String defaultPublicSiteOrigin = 'https://suskiierrand.com';

  final AppFlavor flavor;

  /// Placeholder until Claude Code provisions Supabase projects.
  final String supabaseUrl;

  /// PUBLIC anon key only. Placeholder until backend exists.
  final String supabaseAnonKey;

  final String aiServiceBaseUrl;

  /// Crash reporting. Empty disables it (the default for local builds);
  /// a DSN is a public client key, not a secret.
  final String sentryDsn;

  /// Store listings and the in-app legal links point here. Hosted by the
  /// marketing site; the documents themselves are counsel's (OD-24).
  final String privacyPolicyUrl;
  final String termsUrl;
  final String supportEmail;

  /// Google sign-in OAuth client IDs (public identifiers, not secrets). The
  /// web client ID is the audience of the ID token Supabase verifies; the iOS
  /// one is what the iOS SDK signs in with. Empty: Google sign-in is not set
  /// up for this build.
  final String googleWebClientId;
  final String googleIosClientId;

  /// Google Maps SDK key (a restricted client key; it ships in the binary).
  /// Injected at build time from a CI secret, never committed (it would trip
  /// the secret scanner). Empty: screens show a location fallback, because
  /// the native SDK refuses to draw a map without one.
  final String googleMapsApiKey;

  bool get hasMaps => googleMapsApiKey.isNotEmpty;

  /// Firebase Cloud Messaging for push (Android). Public client identifiers,
  /// injected at build time from CI like the Maps key, never committed: the
  /// API key would trip the secret scanner. All four empty: no push, and the
  /// in-app inbox is the only way a person hears about an update.
  final String firebaseApiKey;
  final String firebaseAppId;
  final String firebaseMessagingSenderId;
  final String firebaseProjectId;

  bool get hasPush =>
      firebaseApiKey.isNotEmpty &&
      firebaseAppId.isNotEmpty &&
      firebaseMessagingSenderId.isNotEmpty &&
      firebaseProjectId.isNotEmpty;

  /// RevenueCat public SDK keys (`goog_…`, `appl_…`), one per store, for the
  /// Suskii Meet VIP subscription. Public client keys, never the `sk_` secret
  /// key. Empty: subscriptions are not offered on that platform and nothing
  /// calls RevenueCat.
  final String revenueCatAndroidKey;
  final String revenueCatIosKey;

  /// Where links meant for people outside the app point (a referral
  /// invitation). See [referralShareLink].
  final String publicSiteOrigin;

  bool get isProd => flavor == AppFlavor.prod;

  /// True when no backend is configured and every repository is the mock:
  /// the only case in which demo affordances ("any code signs you in",
  /// simulated offline) may appear (audit 2026-09-27 Y.8).
  bool get usesMockBackend => supabaseUrl.isEmpty || supabaseAnonKey.isEmpty;

  static AppConfig fromEnvironment() {
    const flavorName = String.fromEnvironment(
      'APP_FLAVOR',
      defaultValue: 'dev',
    );
    const siteOrigin = String.fromEnvironment('PUBLIC_SITE_ORIGIN');
    return AppConfig(
      flavor: AppFlavor.values.asNameMap()[flavorName] ?? AppFlavor.dev,
      supabaseUrl: const String.fromEnvironment('SUPABASE_URL'),
      supabaseAnonKey: const String.fromEnvironment('SUPABASE_ANON_KEY'),
      aiServiceBaseUrl: const String.fromEnvironment('AI_SERVICE_URL'),
      sentryDsn: const String.fromEnvironment('SENTRY_DSN'),
      privacyPolicyUrl: const String.fromEnvironment('PRIVACY_POLICY_URL'),
      termsUrl: const String.fromEnvironment('TERMS_URL'),
      supportEmail: const String.fromEnvironment('SUPPORT_EMAIL'),
      googleWebClientId: const String.fromEnvironment('GOOGLE_WEB_CLIENT_ID'),
      googleIosClientId: const String.fromEnvironment('GOOGLE_IOS_CLIENT_ID'),
      googleMapsApiKey: const String.fromEnvironment('GOOGLE_MAPS_API_KEY'),
      firebaseApiKey: const String.fromEnvironment('FIREBASE_ANDROID_API_KEY'),
      firebaseAppId: const String.fromEnvironment('FIREBASE_ANDROID_APP_ID'),
      firebaseMessagingSenderId: const String.fromEnvironment(
        'FIREBASE_MESSAGING_SENDER_ID',
      ),
      firebaseProjectId: const String.fromEnvironment('FIREBASE_PROJECT_ID'),
      revenueCatAndroidKey: const String.fromEnvironment(
        'REVENUECAT_ANDROID_KEY',
      ),
      revenueCatIosKey: const String.fromEnvironment('REVENUECAT_IOS_KEY'),
      publicSiteOrigin: siteOrigin.isEmpty
          ? defaultPublicSiteOrigin
          : siteOrigin,
    );
  }
}

/// The invitation link for referral [code], on the public website at
/// [origin]. Only an https origin is used; anything else is the default
/// site. The code travels in the link itself, so it can still be read and
/// typed into the app where the page does not fill it in.
String referralShareLink(
  String code, {
  String origin = AppConfig.defaultPublicSiteOrigin,
}) {
  final parsed = Uri.tryParse(origin);
  final site = parsed != null && parsed.scheme == 'https' && parsed.host != ''
      ? Uri(
          scheme: 'https',
          host: parsed.host,
          port: parsed.hasPort ? parsed.port : null,
        )
      : Uri.parse(AppConfig.defaultPublicSiteOrigin);
  return site
      .replace(
        path: '/en/referrals',
        queryParameters: <String, String>{'code': code},
      )
      .toString();
}

/// What is wrong with [key] as the Supabase key an app carries, or null.
///
/// An app may carry only the publishable key: `sb_publishable_...`, or a JWT
/// made out for the `anon` role. A secret key (`sb_secret_...`) or a JWT made
/// out for any other role is the server's own and would let every request
/// past row-level security, so the app refuses to start with one. Only a key
/// positively identified is refused: one that cannot be read, or a JWT with
/// no role in it, is let through, so a change in the provider's key format
/// can never stop the app from starting. The answer never contains the key.
String? clientKeyProblem(String key) {
  final trimmed = key.trim();
  if (trimmed.startsWith('sb_secret_')) return 'a secret key';
  final parts = trimmed.split('.');
  if (parts.length != 3) return null;
  try {
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final role = claims is Map ? claims['role'] : null;
    if (role is String && role != 'anon') return 'a key for another role';
  } on Object {
    return null;
  }
  return null;
}

final RegExp _codeInLink = RegExp('[?&]code=([a-z0-9]+)', caseSensitive: false);
final RegExp _referralCode = RegExp(r'^[A-HJ-NP-Z2-9]{8}$');

/// The referral code in what somebody typed or pasted, as the server keeps
/// it: capitals, no spaces, taken out of a whole invitation link or message
/// ([referralShareLink]). Null when it holds none. Codes never have an I, O,
/// 0 or 1, which are easily taken for each other.
String? referralCodeFrom(String typed) {
  final text = _codeInLink.firstMatch(typed)?.group(1) ?? typed;
  final code = text.replaceAll(RegExp(r'\s'), '').toUpperCase();
  return _referralCode.hasMatch(code) ? code : null;
}
