import 'package:supabase_flutter/supabase_flutter.dart';

import 'secure_session_storage.dart';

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
