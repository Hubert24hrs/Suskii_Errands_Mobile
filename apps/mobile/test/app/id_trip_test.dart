import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/provider_kyc.dart';
import 'package:suskii_mobile/app/providers.dart';

/// One sending of an ID belongs to the person who began it.
void main() {
  late StreamController<AuthState> session;
  late ProviderContainer container;

  final ada = MockDatabase().users['user-ada']!;
  const signedOut = AuthState(status: AuthStatus.signedOut);
  // Signed in, and the profile cannot be read just now.
  const unread = AuthState(status: AuthStatus.signedIn);
  AuthState signedIn(String id) => AuthState(
    status: AuthStatus.signedIn,
    user: ada.copyWith(id: id),
  );

  Future<void> say(AuthState state) async {
    session.add(state);
    await pumpEventQueue();
  }

  setUp(() {
    session = StreamController<AuthState>();
    container = ProviderContainer(
      overrides: [authStateProvider.overrideWith((ref) => session.stream)],
    )..listen(authStateProvider, (_, _) {});
  });
  tearDown(() {
    container.dispose();
    unawaited(session.close());
  });

  IdTrip? trip() => container.read(idTripProvider);

  test('is on its way until it ends, and says nothing after that', () async {
    await say(signedIn('a'));
    final run = IdTripRun(container)..at(IdTrip.uploading);
    expect(trip(), IdTrip.uploading);
    run.at(IdTrip.sending);
    expect(trip(), IdTrip.sending);
    expect(run.over, isFalse);
    run.end();
    expect(trip(), isNull);
    expect(run.over, isTrue);

    // A late word of the first one is not about the second.
    final second = IdTripRun(container)..at(IdTrip.uploading);
    run
      ..at(IdTrip.sending)
      ..end();
    expect(trip(), IdTrip.uploading);
    second.end();
    expect(trip(), isNull);
  });

  for (final (String what, List<AuthState> then, bool over)
      in <(String, List<AuthState>, bool)>[
        ('signed out', <AuthState>[signedOut], true),
        (
          'signed out, and in again before anybody looks',
          <AuthState>[signedOut, signedIn('a')],
          true,
        ),
        ('somebody else, without a word between', [signedIn('b')], true),
        ('read again', <AuthState>[signedIn('a')], false),
        ('not readable for a while', <AuthState>[unread, signedIn('a')], false),
        (
          'not readable, and then somebody else',
          <AuthState>[unread, signedIn('b')],
          true,
        ),
      ]) {
    test('the account is $what: ${over ? 'over' : 'it goes on'}', () async {
      await say(signedIn('a'));
      final run = IdTripRun(container)..at(IdTrip.sending);
      for (final state in then) {
        await say(state);
      }
      expect(run.over, over);
      expect(trip(), over ? isNull : IdTrip.sending);
      run.end();
    });
  }

  test('begun while nobody could tell whose it is, it is theirs who turns up '
      'first', () async {
    await say(unread);
    final run = IdTripRun(container)..at(IdTrip.sending);
    await say(signedIn('a'));
    expect(run.over, isFalse);
    await say(signedIn('b'));
    expect(run.over, isTrue);
  });
}
