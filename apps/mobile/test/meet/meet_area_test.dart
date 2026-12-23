import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// The area people are found by (finding M18): it can be set and corrected
/// after sign-up, and a limit is said in words, never as "in a moment".
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  MockMeetPerson ada(TestApp app) => app.database.meet.people['meet-p-ada']!;

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    void Function(TestApp app)? prepare,
    GeoPoint at = const GeoPoint(latitude: 9.06, longitude: 7.49),
    double textScale = 1,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(_At(at))],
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

  Future<void> set(WidgetTester tester, String button) async {
    await tester.tap(byKey(button));
    await settle(tester);
    await tester.tap(byKey('meet.area.continue'));
    await settle(tester);
  }

  testWidgets('"Set your area" leads to where it is set', (tester) async {
    // What a change of country leaves behind.
    final app = await open(
      tester,
      AppRoutes.meetMe,
      prepare: (app) => ada(app).areaLabel = null,
    );
    final todo = byKey('meet.account.todo.area');
    await tester.scrollUntilVisible(
      todo,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    await tester.tap(todo);
    await settle(tester);
    expect(find.text(l10n.meetAreaNotSet), findsOneWidget);
    // In sight at once, without looking for it.
    expect(byKey('meet.edit.area').hitTestable(), findsOneWidget);

    await set(tester, 'meet.edit.area');
    expect(ada(app).areaLabel, 'Abuja, FCT');
    expect(find.text('Abuja, FCT'), findsOneWidget);
    expect(find.text(l10n.meetAreaNotSet), findsNothing);

    app.container.read(routerProvider).pop();
    await settle(tester);
    expect(todo, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('somebody who moved changes it, and keeps what they typed', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetMeEdit);
    expect(find.text('Lekki, Lagos'), findsOneWidget);
    await tester.enterText(byKey('meet.edit.bio'), 'New in town.');
    await settle(tester);
    await set(tester, 'meet.edit.area');
    expect(ada(app).areaLabel, 'Abuja, FCT');
    expect(find.text('Abuja, FCT'), findsOneWidget);
    expect(find.text('New in town.'), findsOneWidget);
    // Only the area was saved.
    expect(ada(app).bio, isNot('New in town.'));
    await app.dispose(tester);
  });

  for (final (String name, String route, String button)
      in <(String, String, String)>[
        ('the edit page', AppRoutes.meetMeEdit, 'meet.edit.area'),
        ('Nearby', AppRoutes.meetNearby, 'meet.area.edit'),
      ]) {
    testWidgets('$name says how often it can be changed', (tester) async {
      final app = await open(tester, route);
      await set(tester, button);
      expect(ada(app).areaLabel, 'Abuja, FCT');
      expect(find.text(l10n.meetAreaOften), findsNothing);

      await set(tester, button);
      expect(find.text(l10n.meetAreaOften), findsOneWidget);
      expect(find.text(l10n.errMeetRateLimited), findsNothing);
      await app.dispose(tester);
    });
  }

  testWidgets('so does signing up, once the profile is live', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetOnboarding,
      prepare: (app) => ada(app).areaSetAt = clock.now().toUtc().subtract(
        const Duration(hours: 5),
      ),
    );
    // Name, photos, intent, you: already filled in for Ada.
    for (var i = 0; i < 4; i++) {
      await tester.tap(byKey('meet.onboarding.next'));
      await settle(tester);
    }
    await set(tester, 'meet.onboarding.area');
    expect(find.text(l10n.meetAreaOften), findsOneWidget);
    expect(ada(app).areaLabel, 'Lekki, Lagos');
    await app.dispose(tester);
  });

  testWidgets('the edit page fits twice the text size', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetMeEdit,
      textScale: 2,
      prepare: (app) => ada(app).areaLabel = null,
    );
    expect(tester.takeException(), isNull);
    expect(byKey('meet.edit.area').hitTestable(), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a sixth pose in a day is refused in words too', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetMeVerify,
      prepare: (app) => app.database.meet.poseTimes['user-ada'] = <DateTime>[
        for (var i = 1; i <= 5; i++)
          clock.now().toUtc().subtract(Duration(hours: i)),
      ],
    );
    await tester.tap(byKey('meet.verify.consent'));
    await settle(tester);
    await tester.tap(byKey('meet.verify.start'));
    await settle(tester);
    expect(find.text(l10n.meetVerifyOften), findsOneWidget);
    expect(find.text(l10n.errMeetRateLimited), findsNothing);
    await app.dispose(tester);
  });
}

/// A phone that may say where it is.
class _At implements DeviceLocation {
  const _At(this.point);

  final GeoPoint point;

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationAccess> ensureAccess() async => LocationAccess.granted;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      LocationReading.fix(point);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
