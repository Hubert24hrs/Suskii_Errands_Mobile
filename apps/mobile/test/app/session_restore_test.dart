import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:suskii_data/suskii_data.dart';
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

  Future<Session?> start([SessionClock? sessionClock]) async {
    await initializeBackend(
      url: backend,
      publishableKey: 'publishable',
      sessionClock: sessionClock,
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

  // The app's own start, with the parts of SessionClock connected to it.
  test('a phone two hours ahead renews once and stays signed in', () async {
    var ahead = const Duration(hours: 2);
    DateTime serverNow() => DateTime.now().subtract(ahead);
    stored['supabase.session.new-ref.supabase.co'] = _session(
      userId,
      expiresAt: serverNow().add(const Duration(minutes: 20)),
    );
    var renewals = 0;
    final clock = SessionClock(
      MockClient((http.Request request) async {
        renewals++;
        return http.Response(
          _session(
            userId,
            expiresAt: serverNow().add(const Duration(hours: 1)),
          ),
          200,
          headers: <String, String>{'date': HttpDate.format(serverNow())},
        );
      }),
    );

    await start(clock);
    final auth = Supabase.instance.client.auth;
    await auth.onAuthStateChange.firstWhere(
      (AuthState state) => state.event == AuthChangeEvent.tokenRefreshed,
    );

    expect(auth.currentSession!.isExpired, isFalse);
    expect((await auth.getSession())?.user.id, userId);
    expect(renewals, 1);

    // The clock is put right in the phone's settings, and by the server the
    // sign-in ends meanwhile. Whoever asks first gets a good token.
    ahead = Duration.zero;
    final binding = TestWidgetsFlutterBinding.instance;
    <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
    ].forEach(binding.handleAppLifecycleStateChanged);

    expect(auth.currentSession!.isExpired, isTrue);
    expect((await auth.getSession())!.isExpired, isFalse);
    expect(renewals, 2);
  });
}

/// The token expires in an hour, so restoring it needs no network.
String _unexpiredSession(String userId) =>
    _session(userId, expiresAt: DateTime.now().add(const Duration(hours: 1)));

/// The shape `supabase_flutter` persists, and GoTrue answers.
String _session(String userId, {required DateTime expiresAt}) {
  final claims = utf8.encode(
    jsonEncode(<String, Object>{
      'sub': userId,
      'exp': expiresAt.millisecondsSinceEpoch ~/ 1000,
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
