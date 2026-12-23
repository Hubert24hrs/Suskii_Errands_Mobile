import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Every list of meet-ups (finding P5): the reason comes first, the phone's
/// own question only when somebody taps, and there is a list whatever the
/// answer is.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route,
    _Phone phone, {
    bool meet = false,
    double textScale = 1,
    void Function(TestApp app)? prepare,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(phone),
        ...overrides,
      ],
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = meet;
    prepare?.call(app);
    // Two steps: the first reads whether Meet is on.
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  Future<void> ask(WidgetTester tester) async {
    await tester.tap(byKey('meet.near.ask'));
    await settle(tester);
  }

  for (final (String name, String route, bool meet) in <(String, String, bool)>[
    ('the meet-ups page', AppRoutes.meet, false),
    ('Events in Meet', AppRoutes.meetEvents, true),
    ('Nearby in Meet', AppRoutes.meetNearby, true),
  ]) {
    testWidgets('$name says why before the phone asks', (tester) async {
      final phone = _Phone(answers: LocationAccess.denied);
      final app = await open(tester, route, phone, meet: meet);
      if (route == AppRoutes.meetNearby) {
        await tester.tap(find.text(l10n.meetEvents));
        await settle(tester);
      }
      expect(phone.asked, 0);
      expect(find.text(l10n.meetNearWhy), findsOneWidget);
      // Nothing is held back until then.
      expect(byKey('meet.card.meet-1'), findsWidgets);

      // Refused once: the same list, and it can be asked again.
      await ask(tester);
      expect(phone.asked, 1);
      expect(byKey('meet.card.meet-1'), findsWidgets);
      expect(find.text(l10n.meetNearWhy), findsOneWidget);

      // Refused for good: no button that does nothing, but what to do.
      phone.answers = LocationAccess.blocked;
      await ask(tester);
      expect(phone.asked, 2);
      expect(byKey('meet.card.meet-1'), findsWidgets);
      expect(find.text(l10n.meetNearWhy), findsNothing);
      expect(find.text(l10n.meetNearBlocked), findsOneWidget);
      await tester.tap(byKey('meet.near.settings'));
      await settle(tester);
      expect(phone.opened, <String>['app']);

      // Allowed there, and back.
      phone.answers = LocationAccess.granted;
      await ask(tester);
      expect(find.text(l10n.meetNearBlocked), findsNothing);
      expect(byKey('meet.near.ask'), findsNothing);
      expect(byKey('meet.card.meet-1'), findsWidgets);
      await app.dispose(tester);
    });
  }

  testWidgets('location switched off, or a phone that cannot tell: said, with '
      'the way out', (tester) async {
    final phone = _Phone(answers: LocationAccess.serviceOff, allowed: true);
    final app = await open(tester, AppRoutes.meet, phone);
    expect(phone.asked, 0);
    expect(find.text(l10n.meetNearWhy), findsOneWidget);

    await ask(tester);
    expect(find.text(l10n.mapLocationOff), findsOneWidget);
    await tester.tap(byKey('meet.near.settings'));
    await settle(tester);
    expect(phone.opened, <String>['location']);

    phone
      ..answers = LocationAccess.granted
      ..at = null;
    await ask(tester);
    expect(find.text(l10n.errLocationUnavailable), findsOneWidget);
    expect(byKey('meet.near.settings'), findsNothing);
    expect(byKey('meet.near.ask'), findsOneWidget);
    expect(byKey('meet.card.meet-1'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('allowed: the list says how far, and the reason goes', (
    tester,
  ) async {
    final phone = _Phone(answers: LocationAccess.granted);
    final app = await open(tester, AppRoutes.meet, phone);
    expect(find.textContaining('km away'), findsNothing);
    await ask(tester);
    expect(phone.asked, 1);
    expect(find.textContaining('km away'), findsWidgets);
    expect(find.text(l10n.meetNearWhy), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a phone that already said yes is read without a word', (
    tester,
  ) async {
    final phone = _Phone(answers: LocationAccess.granted, allowed: true);
    final app = await open(tester, AppRoutes.meet, phone);
    expect(phone.asked, 0);
    expect(find.textContaining('km away'), findsWidgets);
    expect(find.text(l10n.meetNearWhy), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('far from every meet-up, the others are still there', (
    tester,
  ) async {
    final phone = _Phone(
      answers: LocationAccess.granted,
      at: const GeoPoint(latitude: 12, longitude: 8.52),
    );
    final app = await open(tester, AppRoutes.meet, phone);
    await ask(tester);
    expect(byKey('meet.card.meet-1'), findsOneWidget);
    expect(find.text(l10n.meetNearNone), findsOneWidget);
    expect(find.text(l10n.meetEmptyTitle), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('Events are near you only once somebody knows where that is', (
    tester,
  ) async {
    final phone = _Phone(answers: LocationAccess.granted);
    final app = await open(tester, AppRoutes.meetEvents, phone, meet: true);
    Future<void> showHeading() async {
      await tester.scrollUntilVisible(
        byKey('meet.events.near.meet-1'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await settle(tester);
    }

    await showHeading();
    expect(find.text(l10n.meetEventsNearYou), findsNothing);
    expect(find.text(l10n.meetEventsUpcoming), findsOneWidget);
    await tester.scrollUntilVisible(
      byKey('meet.near.ask'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    await ask(tester);
    await showHeading();
    expect(find.text(l10n.meetEventsNearYou), findsOneWidget);
    expect(find.text(l10n.meetEventsUpcoming), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('with nothing to show there is no reason to ask', (tester) async {
    final phone = _Phone(answers: LocationAccess.granted);
    final app = await open(
      tester,
      AppRoutes.meet,
      phone,
      prepare: (app) => app.database.meetups.clear(),
    );
    expect(find.text(l10n.meetEmptyTitle), findsOneWidget);
    expect(find.text(l10n.meetNearWhy), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a list that cannot be read says so at once', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meet,
      _Phone(answers: LocationAccess.denied),
      overrides: <Override>[
        meetupRepositoryProvider.overrideWith(
          (Ref ref) => _Offline(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(find.text(l10n.actionRetry), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('pulling down reads them again, and ends when it cannot', (
    tester,
  ) async {
    late _Offline meetups;
    final app = await open(
      tester,
      AppRoutes.meet,
      _Phone(answers: LocationAccess.denied),
      overrides: <Override>[
        meetupRepositoryProvider.overrideWith(
          (Ref ref) => meetups = _Offline(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            offline: false,
          ),
        ),
      ],
    );
    Future<void> pull() async {
      await tester.fling(byKey('meet.card.meet-1'), const Offset(0, 500), 1500);
      await settle(tester);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    }

    final all = app.database.meetups;
    all['meet-1'] = all['meet-1']!.copyWith(title: 'Sunday book club');
    await pull();
    expect(find.text('Sunday book club'), findsOneWidget);

    // No connection: what was there stays there.
    meetups.offline = true;
    await pull();
    expect(find.text('Sunday book club'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the reason fits twice the text size', (tester) async {
    final phone = _Phone(answers: LocationAccess.blocked);
    final app = await open(tester, AppRoutes.meet, phone, textScale: 2);
    Future<void> show(String key) => tester.scrollUntilVisible(
      byKey(key),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await show('meet.near.ask');
    expect(find.text(l10n.meetNearWhy), findsOneWidget);
    await ask(tester);
    await show('meet.near.settings');
    expect(find.text(l10n.meetNearBlocked), findsOneWidget);
    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });
}

/// An Android phone, counting what brings up its own question.
class _Phone implements DeviceLocation {
  _Phone({
    required this.answers,
    this.allowed = false,
    this.at = const GeoPoint(latitude: 6.45, longitude: 3.39),
  });

  /// What asking comes to.
  LocationAccess answers;
  bool allowed;

  /// Null: it cannot tell.
  GeoPoint? at;
  int asked = 0;
  final List<String> opened = <String>[];

  /// After a refusal for good too: Android does not tell the two apart.
  @override
  Future<bool> canAsk() async => !allowed;

  @override
  Future<LocationAccess> ensureAccess() async {
    asked += 1;
    allowed =
        answers == LocationAccess.granted ||
        answers == LocationAccess.serviceOff;
    return answers;
  }

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    // As the real one: asking for a fix asks for permission first.
    if (!allowed) asked += 1;
    final at = this.at;
    return allowed && answers == LocationAccess.granted && at != null
        ? LocationReading.fix(at)
        : const LocationReading.missing('location_unavailable');
  }

  @override
  Future<bool> openSettings() async {
    opened.add('app');
    return true;
  }

  @override
  Future<bool> openLocationSettings() async {
    opened.add('location');
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Offline extends MockMeetupRepository {
  _Offline(super.db, super.behavior, {this.offline = true});

  bool offline;

  @override
  Future<List<Meetup>> listMeetups({
    GeoPoint? near,
    int radiusKm = 50,
    MeetupTopic? topic,
  }) => offline
      ? Future<List<Meetup>>.error(const AppError(ErrorCodes.network))
      : super.listMeetups(near: near, radiusKm: radiusKm, topic: topic);
}
