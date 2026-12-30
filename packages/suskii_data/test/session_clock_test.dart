import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:http_parser/http_parser.dart' show formatHttpDate;
import 'package:supabase/supabase.dart' hide AuthState;
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The project a phone talks to. GoTrue reads the device's clock itself, so a
/// phone that runs two hours ahead is one whose server is two hours behind.
class _Server {
  _Server({this.deviceAhead = Duration.zero});

  Duration deviceAhead;
  int renewals = 0;
  int reads = 0;
  int refused = 0;
  int _serial = 0;

  DateTime get now => DateTime.now().subtract(deviceAhead);

  /// A sign-in the server gave out [age] ago, as it is answered and stored.
  Map<String, Object?> session({Duration age = Duration.zero}) {
    final issued = now.subtract(age);
    final serial = ++_serial;
    String part(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    return <String, Object?>{
      'access_token': <String>[
        part(<String, String>{'alg': 'HS256', 'typ': 'JWT'}),
        part(<String, Object>{
          'sub': 'u1',
          'exp':
              issued.add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
              1000,
        }),
        'signature$serial',
      ].join('.'),
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'refresh-$serial',
      'user': <String, Object?>{
        'id': 'u1',
        'aud': 'authenticated',
        'created_at': '2026-12-01T00:00:00Z',
        'app_metadata': <String, Object?>{},
        'user_metadata': <String, Object?>{},
      },
    };
  }

  Future<http.Response> answer(http.Request request) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final (int status, Object body) = _answer(request);
    return http.Response(
      jsonEncode(body),
      status,
      headers: <String, String>{
        'content-type': 'application/json',
        'date': formatHttpDate(now),
      },
      request: request,
    );
  }

  (int, Object) _answer(http.Request request) {
    if (request.url.path == '/auth/v1/token') {
      if (request.url.queryParameters['grant_type'] == 'refresh_token') {
        renewals++;
      }
      return (200, session());
    }
    final payload = request.headers['Authorization']!.split('.')[1];
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(payload))),
    ) as Map<String, dynamic>;
    if ((claims['exp'] as int) * 1000 <= now.millisecondsSinceEpoch) {
      refused++;
      return (
        401,
        <String, String>{'code': 'PGRST303', 'message': 'JWT expired'},
      );
    }
    reads++;
    return (
      200,
      <String, Object?>{
        'user_id': 'u1',
        'display_name': 'Ada',
        'country_code': 'NG',
        'created_at': '2026-12-01T00:00:00Z',
      },
    );
  }
}

/// The app's own chain: the client, the clock, and the sign-in state the
/// router waits for, which reads the profile at every event.
class _Phone {
  _Phone(this.server) {
    client = SupabaseClient(
      'https://project.supabase.co',
      'publishable',
      httpClient: clock.client,
    );
    clock.follow(client.auth);
    _states = auth.authStateChanges().listen(states.add);
  }

  final _Server server;
  late final SessionClock clock = SessionClock(MockClient(server.answer));
  late final SupabaseClient client;
  late final StreamSubscription<AuthState> _states;
  final List<AuthState> states = <AuthState>[];

  late final SupabaseAuthRepository auth = SupabaseAuthRepository(
    SupabaseGateway(client),
  );

  /// Any page that asks for something: here one's own name.
  Future<String?> ask() async {
    final row = await SupabaseGateway(
      client,
    ).selectSingle('profiles', 'display_name', column: 'user_id', value: 'u1');
    return row?['display_name'] as String?;
  }

  /// What supabase_flutter does with the sign-in it kept.
  Future<void> restore(Map<String, Object?> session) async {
    final kept = jsonEncode(session);
    await client.auth.setInitialSession(kept);
    unawaited(
      client.auth.recoverSession(kept).then((_) {}, onError: (Object _) {}),
    );
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 300));

  Future<void> dispose() async {
    await _states.cancel();
    await clock.dispose();
    await client.dispose();
  }
}

void main() {
  late _Server server;
  late _Phone phone;

  void start({Duration ahead = Duration.zero}) {
    server = _Server(deviceAhead: ahead);
    phone = _Phone(server);
    addTearDown(phone.dispose);
  }

  int endOf(Map<String, Object?> session) =>
      Session.fromJson(jsonDecode(jsonEncode(session)) as Map<String, dynamic>)!
          .expiresAt!;

  for (final hours in <int>[1, 2, 26]) {
    test('$hours h ahead: a new sign-in is used, not renewed for ever', () async {
      start(ahead: Duration(hours: hours));

      await phone.auth.signInWithPassword('a@b.co', 'secret');
      await phone.settle();
      for (var i = 0; i < 5; i++) {
        await phone.ask();
      }
      await phone.settle();

      // Whoever asked for the sign-in goes on before any listener hears of it,
      // which costs one renewal.
      expect(server.renewals, lessThanOrEqualTo(1));
      expect(server.refused, 0);
      expect(phone.states.last.status, AuthStatus.signedIn);
      expect(phone.client.auth.currentSession!.isExpired, isFalse);
    });
  }

  test('ahead: whoever hears of a new sign-in finds its end right', () async {
    start(ahead: const Duration(hours: 2));
    final looksRunOut = <bool>[];
    final heard = phone.client.auth.onAuthStateChange.listen(
      (event) => looksRunOut.add(event.session!.isExpired),
    );
    addTearDown(heard.cancel);

    await phone.auth.signInWithPassword('a@b.co', 'secret');
    await phone.client.auth.refreshSession();
    await phone.settle();

    expect(looksRunOut.length, greaterThanOrEqualTo(2));
    expect(looksRunOut, everyElement(isFalse));
  });

  test('ahead, opened again: renewed once, then used', () async {
    start(ahead: const Duration(hours: 2));

    await phone.restore(server.session(age: const Duration(minutes: 10)));
    await phone.settle();
    await phone.ask();
    await phone.settle();

    expect(server.renewals, 1);
    expect(server.refused, 0);
    expect(phone.states.last.status, AuthStatus.signedIn);
  });

  test('ahead: a session that really ran out is still renewed', () async {
    start(ahead: const Duration(hours: 2));
    await phone.auth.signInWithPassword('a@b.co', 'secret');
    await phone.settle();
    final before = server.renewals;

    await phone.restore(server.session(age: const Duration(hours: 3)));
    await phone.settle();
    await phone.ask();

    expect(server.renewals, before + 1);
    expect(server.refused, 0);
  });

  test('behind: after one refusal the dead sign-in is renewed', () async {
    start(ahead: -const Duration(hours: 2));

    // It ended half an hour ago. The phone believes in another hour and a half.
    await phone.restore(server.session(age: const Duration(minutes: 90)));
    await phone.settle();
    final refused = server.refused;
    final name = await phone.ask();
    await phone.settle();

    expect(refused, 1);
    expect(name, 'Ada');
    expect(server.refused, refused);
    expect(server.renewals, 1);
    expect(phone.states.last.user?.displayName, 'Ada');
  });

  test('the clock is put right while the app is open', () async {
    start(ahead: const Duration(hours: 2));
    await phone.auth.signInWithPassword('a@b.co', 'secret');
    await phone.settle();
    final end = phone.client.auth.currentSession!.expiresAt!;

    server.deviceAhead = Duration.zero;
    // Any answer tells: here one that needs no session.
    await phone.clock.client.get(
      Uri.parse('https://project.supabase.co/auth/v1/token'),
    );

    expect(phone.clock.ahead, Duration.zero);
    expect(
      end - phone.client.auth.currentSession!.expiresAt!,
      closeTo(7200, 3),
    );
  });

  test('the clock is put right while the app is away', () async {
    start(ahead: const Duration(hours: 2));
    await phone.auth.signInWithPassword('a@b.co', 'secret');
    await phone.settle();
    final before = server.renewals;

    // By the server, the sign-in ended an hour ago.
    server.deviceAhead = Duration.zero;
    phone.clock.forget();

    expect(await phone.ask(), 'Ada');
    expect(server.refused, 0);
    expect(server.renewals, before + 1);
  });

  test('away and back, still ahead: renewed once, then used', () async {
    start(ahead: const Duration(hours: 2));
    await phone.auth.signInWithPassword('a@b.co', 'secret');
    await phone.settle();
    final before = server.renewals;

    phone.clock.forget();
    await Future.wait(<Future<String?>>[phone.ask(), phone.ask()]);
    await phone.settle();
    await phone.ask();

    expect(server.refused, 0);
    expect(server.renewals, before + 1);
    expect(phone.clock.ahead, greaterThan(const Duration(minutes: 119)));
  });

  test('a right clock changes nothing, whatever the session', () async {
    start();

    // One renewed at start would show as a renewal, one given a longer life
    // as a later end.
    final kept = server.session(age: const Duration(minutes: 50));
    await phone.restore(kept);
    await phone.settle();
    await phone.ask();

    expect(phone.clock.ahead, Duration.zero);
    expect(phone.client.auth.currentSession!.expiresAt, endOf(kept));
    expect(server.renewals, 0);
    expect(server.refused, 0);
  });

  group('what an answer says about the clock', () {
    final server = DateTime.utc(2026, 12, 30, 12);

    /// The clock after one answer that was asked for [sent] and came
    /// [received] by the device, both counted from the server's noon.
    Future<Duration> after(
      Duration sent,
      Duration received, {
      String? date,
      String path = '/rest/v1/profiles',
    }) async {
      var now = server.add(sent);
      final session = SessionClock(
        MockClient((http.Request request) async {
          now = server.add(received);
          return http.Response(
            '',
            200,
            headers: <String, String>{
              if (date != '') 'date': date ?? formatHttpDate(server),
            },
          );
        }),
      );
      await withClock(
        Clock(() => now),
        () => session.client.get(Uri.parse('https://project.supabase.co$path')),
      );
      return session.ahead;
    }

    test('an hour and more either way', () async {
      expect(
        await after(const Duration(hours: 1), const Duration(minutes: 61)),
        const Duration(minutes: 59, seconds: 59),
      );
      expect(
        await after(-const Duration(hours: 3), -const Duration(minutes: 179)),
        -const Duration(hours: 3, seconds: 1),
      );
    });

    test('an answer that took minutes says nothing against it', () async {
      expect(
        await after(-const Duration(minutes: 4), const Duration(minutes: 3)),
        Duration.zero,
      );
    });

    test('half a minute is covered by the early renewal', () async {
      expect(
        await after(const Duration(seconds: 28), const Duration(seconds: 29)),
        Duration.zero,
      );
      expect(
        await after(-const Duration(seconds: 29), -const Duration(seconds: 28)),
        Duration.zero,
      );
    });

    test('no time, one that cannot be read, or a stored file', () async {
      const wrong = Duration(hours: 2);
      expect(await after(wrong, wrong, date: ''), Duration.zero);
      expect(await after(wrong, wrong, date: 'today'), Duration.zero);
      expect(
        await after(wrong, wrong, path: '/storage/v1/object/avatars/a.jpg'),
        Duration.zero,
      );
    });
  });
}
