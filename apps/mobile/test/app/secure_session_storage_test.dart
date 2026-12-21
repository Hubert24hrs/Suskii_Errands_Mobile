import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/secure_session_storage.dart';

/// The session is kept per backend: an update that moves the app to another
/// Supabase project must not restore a session the old project issued.
void main() {
  const oldBackend = 'https://old-ref.supabase.co';
  const newBackend = 'https://new-ref.supabase.co';
  const newKey = 'supabase.session.new-ref.supabase.co';
  late Map<String, String> stored;

  setUp(() {
    stored = <String, String>{};
    FlutterSecureStorage.setMockInitialValues(stored);
  });

  test('initialize removes the session earlier builds kept under one key, '
      'whatever backend issued it', () async {
    stored['supabase.session'] = 'old session';
    final storage = SecureSessionStorage(newBackend);

    await storage.initialize();

    expect(stored.containsKey('supabase.session'), isFalse);
    expect(await storage.hasAccessToken(), isFalse);
    expect(await storage.accessToken(), isNull);
  });

  test('initialize keeps the session this backend issued, so a restart '
      'stays signed in', () async {
    stored[newKey] = 'current session';
    final storage = SecureSessionStorage(newBackend);

    await storage.initialize();

    expect(await storage.hasAccessToken(), isTrue);
    expect(await storage.accessToken(), 'current session');
  });

  test('a storage that refuses the tidy-up does not stop start-up', () async {
    final storage = SecureSessionStorage(
      newBackend,
      storage: const _DeleteFails(),
    );

    await expectLater(storage.initialize(), completes);
  });

  test('a session written for one backend is invisible to another', () async {
    final a = SecureSessionStorage(oldBackend);
    final b = SecureSessionStorage(newBackend);

    await a.persistSession('a session');

    expect(await b.hasAccessToken(), isFalse);
    expect(await b.accessToken(), isNull);
    await b.removePersistedSession();
    expect(await a.accessToken(), 'a session');
  });

  test('persist, read and remove round trip under the backend host', () async {
    final storage = SecureSessionStorage('$newBackend/');

    await storage.persistSession('first');
    expect(stored, <String, String>{newKey: 'first'});
    expect(await storage.hasAccessToken(), isTrue);
    expect(await storage.accessToken(), 'first');

    await storage.persistSession('refreshed');
    expect(await storage.accessToken(), 'refreshed');

    await storage.removePersistedSession();
    expect(await storage.hasAccessToken(), isFalse);
    expect(await storage.accessToken(), isNull);
    expect(stored, isEmpty);
  });
}

class _DeleteFails extends FlutterSecureStorage {
  const _DeleteFails();

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw PlatformException(code: 'keystore');
}
