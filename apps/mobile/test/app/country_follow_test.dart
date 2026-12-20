import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/country_follow.dart';
import 'package:suskii_mobile/app/providers.dart';

import '../support/harness.dart';

const MethodChannel _region = MethodChannel('suskii/device_region');
const Key _switch = ValueKey<String>('country.follow.switch');

/// Who is signed in, settable from a test.
class _Session extends Notifier<String?> {
  @override
  String? build() => 'user-a';

  void become(String? id) => state = id;
}

final _session = NotifierProvider<_Session, String?>(_Session.new);

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('what the app remembers about a country switch', () {
    var now = DateTime.utc(2026, 12, 20, 9);
    CountrySwitchMemory memory() => CountrySwitchMemory(now: () => now);

    setUp(() => now = DateTime.utc(2026, 12, 20, 9));

    test(
      '"Not now" and a country that is not open hold while the app runs',
      () {
        final m = memory()
          ..holdWhileRunning('rw')
          ..holdWhileRunning('GH');
        now = now.add(const Duration(days: 30));
        expect(m.isHeld('RW'), isTrue);
        expect(m.isHeld('gh'), isTrue);
      },
    );

    test('a refusal for an errand or a business holds for six hours, then '
        'the country is offered again', () {
      final m = memory()..holdWhileBlocked('RW');
      now = now.add(
        CountrySwitchMemory.blockedFor - const Duration(minutes: 1),
      );
      expect(m.isHeld('RW'), isTrue);
      now = now.add(const Duration(minutes: 1));
      expect(m.isHeld('RW'), isFalse);
      expect(m.isHeld('RW'), isFalse);
    });

    test('only the country answered for is held', () {
      final m = memory()..holdWhileBlocked('RW');
      expect(m.isHeld('GH'), isFalse);
      expect(m.isHeld('NG'), isFalse);
    });

    test('it belongs to the signed-in account: another account, or nobody, '
        'starts with nothing held', () {
      final container = ProviderContainer(
        overrides: [
          sessionUserIdProvider.overrideWith((ref) => ref.watch(_session)),
        ],
      );
      addTearDown(container.dispose);
      container.read(countrySwitchMemoryProvider)
        ..holdWhileRunning('GH')
        ..holdWhileBlocked('RW');
      expect(container.read(countrySwitchMemoryProvider).isHeld('RW'), isTrue);

      container.read(_session.notifier).become('user-b');
      expect(container.read(countrySwitchMemoryProvider).isHeld('RW'), isFalse);
      expect(container.read(countrySwitchMemoryProvider).isHeld('GH'), isFalse);

      container.read(countrySwitchMemoryProvider).holdWhileRunning('GH');
      container.read(_session.notifier).become(null);
      expect(container.read(countrySwitchMemoryProvider).isHeld('GH'), isFalse);
    });
  });

  // The phone is on a network in [country]. The demo account is Nigerian and
  // has errands under way, so the server refuses a move to an open country.
  void phoneOn(WidgetTester tester, String country) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _region,
      (call) async => <String, String>{'network': country},
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _region,
        null,
      ),
    );
  }

  Future<TestApp> signedIn(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
    );
    await signInThroughUi(tester);
    await settle(tester);
    return app;
  }

  Future<void> backToTheApp(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  testWidgets('a refused country switch says why, and is not offered again on '
      'every return to the app', (tester) async {
    phoneOn(tester, 'rw');
    final app = await signedIn(tester);

    expect(find.byKey(_switch), findsOneWidget);
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.errCountryChangeBlocked), findsOneWidget);
    expect(find.byKey(_switch), findsNothing);

    // Back to the app: before, the same question came straight back, and it
    // would for as long as the errand ran or the person stayed in a business.
    await backToTheApp(tester);
    expect(find.byKey(_switch), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a refusal while an errand is under way is asked again after six '
      'hours, by when the errand may have ended', (tester) async {
    phoneOn(tester, 'rw');
    var now = DateTime.utc(2026, 12, 20, 9);
    final app = await signedIn(
      tester,
      overrides: [
        countrySwitchMemoryProvider.overrideWith((ref) {
          ref.watch(sessionUserIdProvider);
          return CountrySwitchMemory(now: () => now);
        }),
      ],
    );
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.errCountryChangeBlocked), findsOneWidget);

    now = now.add(const Duration(hours: 5, minutes: 59));
    await backToTheApp(tester);
    expect(find.byKey(_switch), findsNothing);

    now = now.add(const Duration(minutes: 1));
    await backToTheApp(tester);
    expect(find.byKey(_switch), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a country Suskii has not opened says so once, and is not '
      'offered again on every return to the app', (tester) async {
    phoneOn(tester, 'gh');
    final app = await signedIn(tester);

    expect(find.text(l10n.countryFollowTitle(l10n.countryGh)), findsOneWidget);
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.errCountryDisabled), findsOneWidget);

    await backToTheApp(tester);
    expect(find.byKey(_switch), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a refusal belongs to the account: after a sign-out, another '
      'account on the same phone is asked, and can switch', (tester) async {
    phoneOn(tester, 'rw');
    final app = await signedIn(tester);
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.errCountryChangeBlocked), findsOneWidget);

    await app.run(
      tester,
      () => app.container.read(authRepositoryProvider).signOut(),
    );
    // Somebody else with nothing under way signs in on the same phone.
    final first = app.database.users[app.behavior.currentUserId]!;
    app.database.users['user-second'] = first.copyWith(id: 'user-second');
    app.behavior.currentUserId = 'user-second';
    await signInThroughUi(tester);
    await settle(tester);

    expect(find.byKey(_switch), findsOneWidget);
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.countryFollowDone(l10n.countryRw)), findsOneWidget);
    expect(app.database.users['user-second']!.countryCode, 'RW');
    await app.dispose(tester);
  });
}
