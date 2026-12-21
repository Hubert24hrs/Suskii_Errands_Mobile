import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:suskii_mobile/app/auth_client_options.dart';

/// Through the real `Supabase.initialize`, which restores an unexpired
/// session without asking the server: after an update that moves the app to
/// another backend, a person must start signed out, not holding a token the
/// new backend rejects on every call.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const backend = 'https://new-ref.supabase.co';
  const userId = '4d2583da-8de4-49d3-9cd1-37a9a74f55bd';
  late Map<String, String> stored;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    stored = <String, String>{};
    FlutterSecureStorage.setMockInitialValues(stored);
  });

  tearDown(() => Supabase.instance.dispose());

  Future<Session?> start() async {
    await Supabase.initialize(
      url: backend,
      publishableKey: 'publishable',
      authOptions: appAuthClientOptions(backend),
    );
    return Supabase.instance.client.auth.currentSession;
  }

  test('an unexpired session an earlier build kept is not restored', () async {
    stored['supabase.session'] = _unexpiredSession(userId);

    expect(await start(), isNull);
    expect(stored.containsKey('supabase.session'), isFalse);
  });

  test('the session this backend issued is restored', () async {
    stored['supabase.session.new-ref.supabase.co'] = _unexpiredSession(userId);

    expect((await start())?.user.id, userId);
  });
}

/// The shape `supabase_flutter` persists. The token expires in an hour, so
/// restoring it needs no network.
String _unexpiredSession(String userId) {
  final exp =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
      1000;
  final claims = utf8.encode(
    jsonEncode(<String, Object>{
      'sub': userId,
      'exp': exp,
      'role': 'authenticated',
    }),
  );
  return jsonEncode(<String, Object>{
    'access_token':
        'header.${base64Url.encode(claims).replaceAll('=', '')}.signature',
    'expires_in': 3600,
    'refresh_token': 'refresh',
    'token_type': 'bearer',
    'user': <String, Object>{
      'id': userId,
      'app_metadata': <String, Object>{},
      'user_metadata': <String, Object>{},
      'aud': 'authenticated',
      'created_at': '2026-12-01T00:00:00Z',
    },
  });
}
