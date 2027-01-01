import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/meet_providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/meet/common/meet_media.dart';

import '../support/harness.dart';

/// Signing up to Meet, page by page, with the app's own router.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  final next = byKey('meet.onboarding.next');

  String path(TestApp app) => app.container.read(routerProvider).state.uri.path;

  Future<TestApp> open(
    WidgetTester tester,
    void Function(MockMeetDatabase meet) prepare,
  ) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final app = await TestApp.pump(
      tester,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(const _InLagos()),
        meetThumbnailerProvider.overrideWithValue((photo) async => photo),
      ],
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare(app.database.meet);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    return app;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> photo(WidgetTester tester) async {
    await tap(tester, byKey('meet.photo.add.0'));
    await tap(tester, find.text(l10n.captureFromLibrary));
  }

  void setPhotos(MockMeetPerson person, MeetPhotoStatus status) {
    final photos = <MeetOwnPhoto>[
      for (final p in person.photos) p.copyWith(status: status),
    ];
    person.photos
      ..clear()
      ..addAll(photos);
  }

  testWidgets('a new member is through with one press of Finish', (
    tester,
  ) async {
    final app = await open(tester, (meet) => meet.profileOf.remove('user-ada'));
    expect(path(app), AppRoutes.meetOnboarding);

    await tester.enterText(byKey('meet.onboarding.name'), 'Ada');
    await settle(tester);
    await tap(tester, next);
    await photo(tester);
    await tap(tester, next);
    await tap(tester, byKey('meet.intent.${MeetIntent.friendship.wire}'));
    await tap(tester, next);
    await tap(tester, next);
    await tap(tester, byKey('meet.area.continue'));
    expect(find.text('Lekki, Lagos'), findsOneWidget);
    await tap(tester, next);
    await tap(tester, next);
    expect(find.text(l10n.meetOnboardingFinish), findsOneWidget);
    expect(find.text(l10n.meetPhotosReviewNote), findsOneWidget);
    await tap(tester, next);
    expect(path(app), AppRoutes.meetDiscover);
    expect(byKey('meet.inReview'), findsOneWidget);

    // The photo passes while they look at the page.
    final me = app.database.meet.profileOf['user-ada'];
    setPhotos(app.database.meet.people[me]!, MeetPhotoStatus.approved);
    await tester.pump(const Duration(seconds: 61));
    await settle(tester);
    expect(byKey('meet.inReview'), findsNothing);
    expect(byKey('meet.deck'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the last page calls no photo "being checked" that is through', (
    tester,
  ) async {
    final app = await open(tester, (meet) => meet.profileOf.remove('user-ada'));
    await tester.enterText(byKey('meet.onboarding.name'), 'Ada');
    await settle(tester);
    await tap(tester, next);
    await photo(tester);
    final me = app.database.meet.profileOf['user-ada'];
    setPhotos(app.database.meet.people[me]!, MeetPhotoStatus.approved);
    await tap(tester, next);
    await tap(tester, byKey('meet.intent.${MeetIntent.friendship.wire}'));
    await tap(tester, next);
    await tap(tester, next);
    await tap(tester, byKey('meet.area.continue'));
    await tap(tester, next);
    await tap(tester, next);
    expect(find.text(l10n.meetOnboardingFinish), findsOneWidget);
    expect(find.text(l10n.meetPhotosReviewNote), findsNothing);
    await tap(tester, next);
    expect(byKey('meet.deck'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('somebody who left goes on where they were', (tester) async {
    final app = await open(tester, (meet) => meet.profileOf.remove('user-ada'));
    await tester.enterText(byKey('meet.onboarding.name'), 'Ada');
    await settle(tester);
    await tap(tester, next);
    await photo(tester);
    final router = app.container.read(routerProvider)
      ..go(AppRoutes.customerHome);
    await settle(tester);

    // The server has an answer to this page from the start, and it is not
    // theirs.
    router.go(AppRoutes.meetOnboarding);
    await settle(tester);
    expect(find.text(l10n.meetOnboardingIntent), findsOneWidget);
    await tap(tester, byKey('meet.intent.${MeetIntent.friendship.wire}'));
    await tap(tester, next);
    expect(find.text(l10n.meetYouTitle), findsOneWidget);
    router.go(AppRoutes.customerHome);
    await settle(tester);

    router.go(AppRoutes.meetOnboarding);
    await settle(tester);
    expect(find.text(l10n.meetYouTitle), findsOneWidget);
    await tap(tester, byKey('meet.gender.${MeetGender.woman.name}'));
    await tap(tester, byKey('meet.gender.consent'));
    await tap(tester, next);
    await tap(tester, find.text(l10n.actionCancel));
    router.go(AppRoutes.customerHome);
    await settle(tester);

    // Everything but the area, so what is kept of it is said at once.
    router.go(AppRoutes.meetOnboarding);
    await settle(tester);
    await tap(tester, byKey('meet.area.continue'));
    expect(byKey('meet.onboarding.areaSet'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('whoever only wanted a look gets back to the errands', (
    tester,
  ) async {
    final app = await open(tester, (_) {});
    final router = app.container.read(routerProvider);
    app.database.meet.people['meet-p-ada']!
      ..areaLabel = null
      ..gender = null;
    app.container.invalidate(meetMyProfileProvider);
    router.go(AppRoutes.meetOnboarding);
    await settle(tester);
    expect(find.text(l10n.meetYouTitle), findsOneWidget);
    await tap(tester, byKey('meet.onboarding.close'));
    expect(path(app), AppRoutes.customerHome);

    // The phone's own Back goes page by page, and out from the first one.
    router.go(AppRoutes.meetOnboarding);
    await settle(tester);
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await settle(tester);
    }

    await back();
    expect(find.text(l10n.meetOnboardingIntent), findsOneWidget);
    await back();
    expect(find.text(l10n.meetOnboardingPhotos), findsOneWidget);
    await back();
    expect(find.text(l10n.meetOnboardingName), findsOneWidget);
    await back();
    expect(path(app), AppRoutes.customerHome);
    await app.dispose(tester);
  });

  Future<void> toTheEnd(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tap(tester, next);
    }
    expect(find.text(l10n.meetOnboardingFinish), findsOneWidget);
  }

  testWidgets('a photo refused meanwhile: Finish goes back to the photos', (
    tester,
  ) async {
    final app = await open(tester, (_) {});
    app.container.read(routerProvider).go(AppRoutes.meetOnboarding);
    await settle(tester);
    await toTheEnd(tester);
    final ada = app.database.meet.people['meet-p-ada']!;
    setPhotos(ada, MeetPhotoStatus.rejected);

    await tap(tester, next);
    expect(path(app), AppRoutes.meetOnboarding);
    expect(find.text(l10n.meetOnboardingPhotos), findsOneWidget);
    expect(tester.widget<SButton>(next).onPressed, isNull);
    await app.dispose(tester);
  });

  testWidgets('no connection at Finish: it says so and can be pressed again', (
    tester,
  ) async {
    final app = await open(tester, (_) {});
    app.container.read(routerProvider).go(AppRoutes.meetOnboarding);
    await settle(tester);
    await toTheEnd(tester);

    app.behavior.offline = true;
    await tap(tester, next);
    // A connection that comes back within these seconds is not mentioned.
    final said = find.text(l10n.errNetwork);
    for (var i = 0; i < 60 && said.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(said, findsOneWidget);
    expect(path(app), AppRoutes.meetOnboarding);
    expect(tester.widget<SButton>(next).loading, isFalse);

    app.behavior.offline = false;
    // The message lies over the button until it goes.
    for (var i = 0; i < 10 && said.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tap(tester, next);
    expect(path(app), AppRoutes.meetDiscover);
    await app.dispose(tester);
  });

  testWidgets('without an area Meet says so, and opens once it is set', (
    tester,
  ) async {
    // A change of country leaves this behind, and so does leaving the
    // sign-up right after the photo.
    final app = await open(
      tester,
      (meet) => meet.people['meet-p-ada']!.areaLabel = null,
    );
    expect(path(app), AppRoutes.meetDiscover);
    expect(find.text(l10n.meetAreaNotSet), findsOneWidget);
    expect(find.text(l10n.meetPhotosReviewNote), findsNothing);

    await tap(tester, find.text(l10n.meetTodoArea));
    await tap(tester, byKey('meet.area.continue'));
    expect(byKey('meet.deck'), findsOneWidget);
    expect(find.text(l10n.meetAreaNotSet), findsNothing);
    await app.dispose(tester);
  });
}

class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(const <int>[
      0xFF, 0xD8, // start of a JPEG
      0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, //
      0x11, 0x00,
      0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x00,
      0xFF, 0xD9,
    ]),
    name: 'me.jpg',
    mimeType: 'image/jpeg',
  );
}

class _InLagos implements DeviceLocation {
  const _InLagos();

  @override
  Future<LocationAccess> ensureAccess() async => LocationAccess.granted;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(GeoPoint(latitude: 6.45, longitude: 3.47));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
