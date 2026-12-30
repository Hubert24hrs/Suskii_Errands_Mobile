import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:suskii_data/suskii_data.dart';

import 'secure_session_storage.dart';

/// Opens the app's one connection to its backend. [sessionClock] keeps the
/// sign-in working on a phone whose clock is wrong, and hears of a session
/// before anything in the app does.
Future<void> initializeBackend({
  required String url,
  required String publishableKey,
  SessionClock? sessionClock,
}) async {
  final clock = sessionClock ?? SessionClock();
  await Supabase.initialize(
    url: url,
    publishableKey: publishableKey,
    authOptions: appAuthClientOptions(url),
    httpClient: clock.client,
  );
  clock.follow(Supabase.instance.client.auth);
  // Registered before the pages' own, which ask for things as soon as the app
  // is back in view.
  AppLifecycleListener(onShow: clock.forget);
}

/// How the app's Supabase client keeps and finds its session.
///
/// The session lives in the platform's secure storage (Keychain, Keystore),
/// kept apart for each backend ([backendUrl], the URL the client talks to),
/// and is never taken from a link that opens the app. Every sign-in here is
/// a code typed into the app or the platform's own ID token, so a link that
/// arrives carrying tokens would be somebody else's session, not this
/// person's.
FlutterAuthClientOptions appAuthClientOptions(String backendUrl) =>
    FlutterAuthClientOptions(
      localStorage: SecureSessionStorage(backendUrl),
      detectSessionInUri: false,
    );
