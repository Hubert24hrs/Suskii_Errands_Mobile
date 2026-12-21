import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Persists the Supabase session in the Keychain (iOS) / Keystore-backed
/// encrypted storage (Android) instead of SharedPreferences, which is where
/// `supabase_flutter` puts it by default (audit 2026-09-27 Y.2; spec
/// security.mobile: "Tokens in secure storage").
///
/// Kept per backend, under the host of [backendUrl]: an update that moves
/// the app to another Supabase project must not restore a session that
/// project never issued.
class SecureSessionStorage extends LocalStorage {
  SecureSessionStorage(String backendUrl, {FlutterSecureStorage? storage})
    : _key = 'supabase.session.${Uri.parse(backendUrl).host}',
      _storage =
          storage ??
          const FlutterSecureStorage(
            // Not restored onto a new device: a session belongs to one handset.
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
          );

  final FlutterSecureStorage _storage;
  final String _key;

  // Every earlier build kept the session here, whatever backend it talked to.
  static const String _legacyKey = 'supabase.session';

  /// `supabase_flutter` awaits this before it reads a session, so a session
  /// an earlier build left behind is gone before anything could restore it.
  @override
  Future<void> initialize() async {
    try {
      await _storage.delete(key: _legacyKey);
    } on Object catch (_) {
      // Nothing reads the old key any more, so a failed tidy-up must not
      // stop the app starting.
    }
  }

  @override
  Future<bool> hasAccessToken() => _storage.containsKey(key: _key);

  @override
  Future<String?> accessToken() => _storage.read(key: _key);

  @override
  Future<void> removePersistedSession() => _storage.delete(key: _key);

  @override
  Future<void> persistSession(String persistSessionString) =>
      _storage.write(key: _key, value: persistSessionString);
}
