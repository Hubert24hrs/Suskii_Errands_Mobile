import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// A member's own meet-ups (finding M11): the ones they host and the ones
/// they go to, each saying which, and one that was cancelled saying that.
/// Ada hosts `meet-2`; Chidi hosts `meet-1` and `meet-3`.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    double textScale = 1,
    void Function(TestApp app)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
      overrides: [
        deviceLocationProvider.overrideWithValue(const _NoLocation()),
      ],
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare?.call(app);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  void goTo(TestApp app, String id) =>
      app.database.meetupAttendees[id]!['user-ada'] = DateTime.now();

  /// The card in My meet-ups, not a ticket of the lists under it.
  Finder mine(String id) => find.descendant(
    of: byKey('meet.events.mine'),
    matching: byKey('meet.card.$id'),
    skipOffstage: false,
  );
  Finder says(String id, String words) => find.descendant(
    of: mine(id),
    matching: find.text(words),
    skipOffstage: false,
  );

  testWidgets('Events begins with them, and each says what it is', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetEvents,
      prepare: (app) {
        goTo(app, 'meet-1');
        goTo(app, 'meet-3');
        app.database.meetups['meet-3'] = app.database.meetups['meet-3']!
            .copyWith(status: MeetupStatus.cancelled);
      },
    );
    expect(find.text(l10n.meetTabMine), findsOneWidget);
    // The next one first, and no more than two until all are asked for.
    expect(says('meet-1', l10n.meetYouGoing), findsOneWidget);
    expect(says('meet-2', l10n.meetYouHost), findsOneWidget);
    expect(
      tester.getTopLeft(mine('meet-1')).dy,
      lessThan(tester.getTopLeft(mine('meet-2')).dy),
    );
    expect(mine('meet-3'), findsNothing);

    await tester.tap(byKey('meet.events.mine.all'));
    await settle(tester);
    expect(byKey('meet.events.mine.all'), findsNothing);
    expect(says('meet-3', l10n.meetCancelled), findsOneWidget);
    expect(says('meet-3', l10n.meetYouGoing), findsNothing);

    // From there to the meet-up, to leave it, and it is theirs no more.
    await tester.tap(mine('meet-1'));
    await settle(tester);
    await tester.tap(byKey('meet.leave'));
    await settle(tester);
    app.container.read(routerProvider).go(AppRoutes.meetEvents);
    await settle(tester);
    expect(mine('meet-1'), findsNothing);
    expect(mine('meet-2'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('one that is over comes last, and is not one to leave', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetEvents,
      prepare: (app) {
        goTo(app, 'meet-1');
        final over = DateTime.now().subtract(const Duration(days: 2));
        app.database.meetups['meet-1'] = app.database.meetups['meet-1']!
            .copyWith(
              startsAt: over,
              endsAt: over.add(const Duration(hours: 2)),
            );
      },
    );
    expect(says('meet-1', l10n.meetFinished), findsOneWidget);
    expect(says('meet-1', l10n.meetYouGoing), findsNothing);
    expect(
      tester.getTopLeft(mine('meet-2')).dy,
      lessThan(tester.getTopLeft(mine('meet-1')).dy),
    );
    await tester.ensureVisible(mine('meet-1'));
    await settle(tester);
    await tester.tap(mine('meet-1'));
    await settle(tester);
    expect(find.text('Saturday book club'), findsOneWidget);
    expect(find.text(l10n.meetFinished), findsOneWidget);
    expect(byKey('meet.leave'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('somebody with none sees the events and no empty section', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetEvents,
      prepare: (app) => app.database.meetupHosts['meet-2'] = 'user-chidi',
    );
    expect(find.text(l10n.meetTabMine), findsNothing);
    expect(byKey('meet.events.trending'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('when only they cannot be read, it says so and can try again', (
    tester,
  ) async {
    late _MineFails repository;
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        deviceLocationProvider.overrideWithValue(const _NoLocation()),
        meetupRepositoryProvider.overrideWith(
          (ref) => repository = _MineFails(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(AppRoutes.meetEvents);
    await settle(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    repository.failing = false;
    await tester.tap(find.text(l10n.actionRetry));
    await settle(tester);
    expect(says('meet-2', l10n.meetYouHost), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the Mine tab beside Nearby marks them too', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetNearby,
      prepare: (app) {
        goTo(app, 'meet-3');
        app.database.meetups['meet-3'] = app.database.meetups['meet-3']!
            .copyWith(status: MeetupStatus.cancelled);
      },
    );
    await tester.tap(find.text(l10n.meetEvents));
    await settle(tester);
    await tester.tap(find.text(l10n.meetEventsMine));
    await settle(tester);
    expect(find.text(l10n.meetYouHost), findsOneWidget);
    expect(find.text(l10n.meetCancelled), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('they fit twice the text size', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetEvents,
      textScale: 2,
      prepare: (app) {
        goTo(app, 'meet-1');
        goTo(app, 'meet-3');
      },
    );
    expect(tester.takeException(), isNull);
    expect(mine('meet-1'), findsOneWidget);
    await app.dispose(tester);
  });
}

/// A phone that gives no position. Without one the list of what is on waits
/// for the platform's answer, which never comes in a test.
class _NoLocation implements DeviceLocation {
  const _NoLocation();

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.missing('location_denied');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The person's own meet-ups cannot be read until [failing] is false; the
/// general list can.
class _MineFails extends MockMeetupRepository {
  _MineFails(super.db, super.behavior);

  bool failing = true;

  @override
  Future<List<Meetup>> myMeetups() => failing
      ? Future<List<Meetup>>.error(const AppError(ErrorCodes.network))
      : super.myMeetups();
}
