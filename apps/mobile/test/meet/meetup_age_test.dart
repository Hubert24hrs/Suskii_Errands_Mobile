import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/maps.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';
import '../support/meet_world.dart';

/// Hosting or joining a meet-up takes a date of birth, the way Meet's own
/// door does (contract item 24). Looking at meet-ups takes none, and while
/// Meet is off for somebody nothing is asked. Chidi hosts `meet-1`.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  final step = find.text(l10n.meetupAgeTitle);

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    void Function(TestApp app)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    neverJoinedMeet(app.database.meet);
    prepare?.call(app);
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(byKey(key));
    await settle(tester);
    await tester.tap(byKey(key));
    await settle(tester);
  }

  Future<void> giveAge(WidgetTester tester, int age) async {
    await pickMeetAge(tester, age);
    await tap(tester, 'meet.gate.continue');
  }

  bool going(TestApp app) =>
      app.database.meetupAttendees['meet-1']!.containsKey('user-ada');

  String path(TestApp app) => app.container.read(routerProvider).state.uri.path;

  final detail = AppRoutes.meetDetailPath('meet-1');

  testWidgets('looking asks for nothing, joining asks once and then joins', (
    tester,
  ) async {
    final app = await open(tester, detail);
    expect(find.text('Saturday book club'), findsOneWidget);
    expect(step, findsNothing);

    await tap(tester, 'meet.join');
    expect(step, findsOneWidget);
    // The step of Meet's door: a date, Continue, and one line with a link.
    expect(
      find.text('${l10n.meetGateTermsPrefix} ${l10n.meetGateTermsLink}.'),
      findsOneWidget,
    );
    expect(going(app), isFalse);

    await giveAge(tester, 25);
    expect(app.database.meet.eligibility['user-ada'], MeetEligibility.eligible);
    expect(going(app), isTrue);
    expect(step, findsNothing);
    expect(byKey('meet.leave'), findsOneWidget);

    await tap(tester, 'meet.leave');
    await tap(tester, 'meet.join');
    expect(step, findsNothing);
    expect(going(app), isTrue);
    await app.dispose(tester);
  });

  testWidgets('leaving the question joins nothing, and it is asked again', (
    tester,
  ) async {
    final app = await open(tester, detail);
    await tap(tester, 'meet.join');
    await tap(tester, 'meet.gate.close');
    expect(find.text('Saturday book club'), findsOneWidget);
    expect(going(app), isFalse);
    await tap(tester, 'meet.join');
    expect(step, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the safety centre is a tap away, and leads back to the '
      'question', (tester) async {
    final app = await open(tester, detail);
    await tap(tester, 'meet.join');
    await tap(tester, 'meet.gate.safety');
    expect(byKey('meet.safety.childSafety'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(step, findsOneWidget);
    await giveAge(tester, 25);
    expect(going(app), isTrue);
    await app.dispose(tester);
  });

  testWidgets('under 18 is told gently, and goes back to the meet-up', (
    tester,
  ) async {
    final app = await open(tester, detail);
    await tap(tester, 'meet.join');
    await giveAge(tester, 15);
    expect(find.text(l10n.meetNotYetTitle), findsOneWidget);
    await tap(tester, 'meet.gate.back');
    expect(path(app), detail);
    // Still what they were looking at, though the server would now answer
    // that it isn't there.
    expect(find.text('Saturday book club'), findsOneWidget);
    expect(going(app), isFalse);
    await tap(tester, 'meet.join');
    expect(find.text(l10n.meetNotYetTitle), findsOneWidget);
    expect(byKey('meet.gate.dob'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('an account Meet is closed to is never asked for a date', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetNew,
      prepare: (app) => app.database.meet.eligibility['user-ada'] =
          MeetEligibility.unavailable,
    );
    expect(find.text(l10n.meetGateRefusedTitle), findsOneWidget);
    expect(byKey('meet.gate.dob'), findsNothing);
    expect(byKey('meet.title'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('hosting asks before the form, whichever way it is reached', (
    tester,
  ) async {
    final app = await open(tester, AppRoutes.meetNew);
    expect(step, findsOneWidget);
    expect(byKey('meet.title'), findsNothing);
    await tap(tester, 'meet.gate.close');
    expect(path(app), AppRoutes.meetEvents);

    await tap(tester, 'meet.events.host');
    expect(step, findsOneWidget);
    await giveAge(tester, 25);
    expect(step, findsNothing);
    expect(byKey('meet.title'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('when only the server knew, the form keeps what was typed', (
    tester,
  ) async {
    final app = await open(
      tester,
      AppRoutes.meetNew,
      prepare: (app) => app.database.meet.v5 = false,
    );
    expect(step, findsNothing);
    // Meet opens for the account while the form is on screen.
    app.database.meet.v5 = true;
    final before = app.database.meetups.length;
    for (final (key, words) in <(String, String)>[
      ('meet.title', 'Sunday picnic'),
      ('meet.venue', 'Muri Okunola Park'),
    ]) {
      await tester.enterText(
        find.descendant(of: byKey(key), matching: find.byType(TextField)),
        words,
      );
    }
    tester
        .widget<PickupMap>(find.byType(PickupMap))
        .onChanged(const GeoPoint(latitude: 6.4338, longitude: 3.4290));
    await settle(tester);
    await tester.scrollUntilVisible(
      byKey('meet.publish'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tap(tester, 'meet.publish');
    expect(step, findsOneWidget);
    expect(app.database.meetups.length, before);

    await giveAge(tester, 25);
    // Published once, with the words from before, and on to its page.
    expect(app.database.meetups.length, before + 1);
    final hosted = app.database.meetups.values.singleWhere(
      (m) => m.title == 'Sunday picnic',
    );
    expect(hosted.venueName, 'Muri Okunola Park');
    expect(path(app), AppRoutes.meetDetailPath(hosted.id));
    expect(find.text('Sunday picnic'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a date given on another device since is good enough', (
    tester,
  ) async {
    final app = await open(tester, detail);
    await tap(tester, 'meet.join');
    app.database.meet.eligibility['user-ada'] = MeetEligibility.eligible;
    await giveAge(tester, 25);
    expect(find.text(l10n.errMeetAgeAlreadySet), findsNothing);
    expect(going(app), isTrue);
    await app.dispose(tester);
  });

  testWidgets('with Meet off for the account nothing is asked', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetNew,
      prepare: (app) => app.database.meet.v5 = false,
    );
    expect(step, findsNothing);
    expect(byKey('meet.title'), findsOneWidget);
    app.container.read(routerProvider).go(detail);
    await settle(tester);
    await tap(tester, 'meet.join');
    expect(step, findsNothing);
    expect(going(app), isTrue);
    expect(app.container.read(meetAccessProvider).value?.v5, isFalse);
    await app.dispose(tester);
  });
}
