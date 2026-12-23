import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../fixtures/media/media_fixtures.dart';
import '../support/harness.dart';

/// What the safety team decided, in words (finding M7). The push says only
/// "You have a new update" and opens the Meet account page, or the photo
/// verification.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  AppNotification notice(int id, String what, String outcome) =>
      AppNotification(
        id: '$id',
        kind: 'meet_account',
        title: 'notification.meet.$what.title',
        body: 'notification.meet.$what.$outcome',
        read: false,
        createdAt: DateTime.utc(2026, 12, 20, id),
      );

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  Future<TestApp> open(
    WidgetTester tester,
    List<AppNotification> notices, {
    double textScale = 1,
    bool verified = false,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
    );
    await signInThroughUi(tester);
    app.database.meet
      ..v5 = true
      ..accountNotices['user-ada'] = notices
      ..people['meet-p-ada']!.verified = verified;
    await go(tester, app, AppRoutes.meet);
    await go(tester, app, AppRoutes.meetMe);
    return app;
  }

  testWidgets('a warning is there in words, until it is put away', (
    tester,
  ) async {
    final app = await open(tester, <AppNotification>[
      notice(4, 'warning', 'body'),
    ]);
    expect(find.text(l10n.notifMeetWarningTitle), findsOneWidget);
    expect(find.text(l10n.notifMeetWarningBody), findsOneWidget);
    // And the guidelines it is about.
    expect(byKey('meet.account.notice.action'), findsOneWidget);
    expect(find.text(l10n.meetGuidelines), findsOneWidget);

    await tester.tap(byKey('meet.account.notice.close.4'));
    await settle(tester);
    expect(find.text(l10n.notifMeetWarningTitle), findsNothing);
    await go(tester, app, AppRoutes.meet);
    await go(tester, app, AppRoutes.meetMe);
    expect(find.text(l10n.notifMeetWarningTitle), findsNothing);

    // The next one is a new one, read with Meet's state once a minute.
    app.database.meet.accountNotices['user-ada']!.add(
      notice(9, 'warning', 'body'),
    );
    app.container.invalidate(meetAccessProvider);
    await settle(tester);
    expect(byKey('meet.account.notice.9'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a photo verification that was not approved says so, until the '
      'next selfie', (tester) async {
    final app = await open(tester, <AppNotification>[
      notice(1, 'verification', 'approved'),
      notice(2, 'verification', 'rejected'),
    ]);
    expect(find.text(l10n.notifMeetVerificationTitle), findsOneWidget);
    expect(find.text(l10n.notifMeetVerificationRejected), findsOneWidget);

    await tester.tap(byKey('meet.account.notice.action'));
    await settle(tester);
    expect(byKey('meet.verify.refused'), findsOneWidget);
    expect(find.text(l10n.meetVerifyAgainTips), findsOneWidget);

    final camera = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Camera();
    addTearDown(() => ImagePickerPlatform.instance = camera);
    for (final key in <String>[
      'meet.verify.consent',
      'meet.verify.start',
      'meet.verify.selfie',
    ]) {
      await tester.ensureVisible(byKey(key));
      await settle(tester);
      await tester.tap(byKey(key));
      await settle(tester);
    }
    expect(byKey('meet.verify.inReview'), findsOneWidget);
    app.container.read(routerProvider).pop();
    await settle(tester);
    expect(byKey('meet.account.ring'), findsOneWidget);
    expect(find.text(l10n.notifMeetVerificationRejected), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('an approval, or a badge, leaves no refusal behind', (
    tester,
  ) async {
    final app = await open(tester, <AppNotification>[
      notice(2, 'verification', 'rejected'),
      notice(3, 'verification', 'approved'),
    ]);
    expect(find.text(l10n.notifMeetVerificationTitle), findsNothing);

    app.database.meet
      ..accountNotices['user-ada'] = <AppNotification>[
        notice(5, 'verification', 'rejected'),
      ]
      ..people['meet-p-ada']!.verified = true;
    app.container
      ..invalidate(meetAccessProvider)
      ..invalidate(meetMyProfileProvider);
    await settle(tester);
    expect(find.text(l10n.notifMeetVerificationTitle), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('something taken down says so, and only the newest does', (
    tester,
  ) async {
    final app = await open(tester, <AppNotification>[
      notice(6, 'review', 'overturned'),
      notice(7, 'review', 'upheld'),
    ]);
    expect(find.text(l10n.notifMeetReviewTitle), findsOneWidget);
    expect(find.text(l10n.notifMeetReviewUpheld), findsOneWidget);
    expect(find.text(l10n.notifMeetReviewOverturned), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('all of them fit twice the text size', (tester) async {
    final app = await open(tester, <AppNotification>[
      notice(1, 'warning', 'body'),
      notice(2, 'review', 'upheld'),
      notice(3, 'verification', 'rejected'),
    ], textScale: 2);
    expect(tester.takeException(), isNull);
    expect(byKey('meet.account.notice.1'), findsOneWidget);
    await app.dispose(tester);
  });
}

/// Answers the camera with a photo as a phone writes one.
class _Camera extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(fixtureImage('gps_exif.jpg')),
    name: 'selfie.jpg',
  );
}
