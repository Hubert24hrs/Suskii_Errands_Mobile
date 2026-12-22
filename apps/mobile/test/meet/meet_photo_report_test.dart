import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/in_app_launch.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Any photo can be reported in two taps, as the Meet guidelines say. Somebody
/// opens Tobi's profile, where the two photos move on every three seconds.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> openTobi(
    WidgetTester tester, {
    void Function(TestApp app)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare?.call(app);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container
        .read(routerProvider)
        .go(
          AppRoutes.meetProfilePath('meet-p-tobi'),
          extra: const InAppLaunch(),
        );
    await settle(tester);
    return app;
  }

  int onScreen(WidgetTester tester) => tester
      .widget<PageView>(byKey('meet.profile.photos'))
      .controller!
      .page!
      .round();

  testWidgets('the photo on screen is the one that is reported', (
    tester,
  ) async {
    final app = await openTobi(tester);
    while (onScreen(tester) != 1) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await settle(tester);

    // The photos stand still from here, however long the choice takes.
    await tester.tap(byKey('meet.menu.meet-p-tobi'));
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    expect(onScreen(tester), 1);
    await tester.tap(byKey('meet.menu.reportPhoto'));
    await settle(tester);
    expect(find.text(l10n.meetReportPhoto), findsOneWidget);
    expect(find.text('Tobi'), findsOneWidget);
    await tester.tap(byKey('meet.report.spam'));
    await settle(tester);
    await tester.ensureVisible(byKey('meet.report.send'));
    await settle(tester);
    await tester.tap(byKey('meet.report.send'));
    await settle(tester);

    final report = app.database.meet.reports.single;
    expect(report['subject_kind'], 'meet_photo');
    expect(report['subject_id'], 'meet-p-tobi-ph-2');
    expect(
      app.database.meet.isBlockedPair('meet-p-ada', 'meet-p-tobi'),
      isTrue,
    );
    await app.dispose(tester);
  });

  testWidgets('beside it, the report of the whole profile', (tester) async {
    final app = await openTobi(tester);
    await tester.tap(byKey('meet.menu.meet-p-tobi'));
    await settle(tester);
    await tester.tap(byKey('meet.menu.report'));
    await settle(tester);
    expect(find.text(l10n.meetReportTitle('Tobi')), findsOneWidget);
    await tester.tap(byKey('meet.report.spam'));
    await settle(tester);
    await tester.ensureVisible(byKey('meet.report.send'));
    await settle(tester);
    await tester.tap(byKey('meet.report.send'));
    await settle(tester);
    final report = app.database.meet.reports.single;
    expect(report['subject_kind'], 'meet_profile');
    expect(report['subject_id'], 'meet-p-tobi');
    await app.dispose(tester);
  });

  // A match can still be opened after staff took every photo down.
  testWidgets('without a photo there is none to report', (tester) async {
    final app = await openTobi(
      tester,
      prepare: (app) {
        final photos = app.database.meet.people['meet-p-tobi']!.photos;
        photos.setAll(0, <MeetOwnPhoto>[
          for (final p in photos) p.copyWith(thumbPath: null),
        ]);
      },
    );
    expect(byKey('meet.profile.photos'), findsNothing);
    await tester.tap(byKey('meet.menu.meet-p-tobi'));
    await settle(tester);
    expect(byKey('meet.menu.reportPhoto'), findsNothing);
    expect(byKey('meet.menu.report'), findsOneWidget);
    await app.dispose(tester);
  });
}
