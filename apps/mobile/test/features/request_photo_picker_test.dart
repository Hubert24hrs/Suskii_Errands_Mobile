import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// Hands back a one-pixel JPEG instead of opening the camera or the library.
class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(_jpeg, name: 'photo.jpg', mimeType: 'image/jpeg');
}

final Uint8List _jpeg = Uint8List.fromList(const <int>[
  0xFF, 0xD8, // SOI
  0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11,
  0x00, // SOF0, 1x1
  0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, // SOS
  0x00, // the scan
  0xFF, 0xD9, // EOI
]);

/// Storage that answers when the test says so.
class _Uploads implements MediaUploadRepository {
  final List<Completer<String>> asked = <Completer<String>>[];

  @override
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  }) {
    expect(bucket, UploadBucket.requestMedia);
    asked.add(Completer<String>());
    return asked.last.future;
  }

  void arrive(int index) => asked[index].complete('user-ada/photo$index.jpg');
  void lose(int index) =>
      asked[index].completeError(const AppError(ErrorCodes.network));
}

/// A phone that is not at the customer's home.
class _Phone implements DeviceLocation {
  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(GeoPoint(latitude: 6.47, longitude: 3.56));

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Finds the address of a spot after a while, as a slow network does.
class _SlowPlaces extends MockPlacesRepository {
  _SlowPlaces(super.db, super.behavior);

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async {
    await Future<void>.delayed(const Duration(seconds: 4));
    return super.reverseGeocode(point, language: language);
  }
}

/// Finding 25: the form had no way to add the photos the store page promises.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final add = find.byKey(const ValueKey<String>('create.photo.add'));

  // Scrolled out of view as well, so that a removed one is really gone.
  Finder photo(int number) =>
      find.byKey(ValueKey<String>('create.photo.$number'), skipOffstage: false);

  Future<(TestApp, _Uploads)> openForm(WidgetTester tester) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final uploads = _Uploads();
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        mediaUploadRepositoryProvider.overrideWithValue(uploads),
        deviceLocationProvider.overrideWithValue(_Phone()),
        placesRepositoryProvider.overrideWith(
          (ref) => _SlowPlaces(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
        homePlaceProvider.overrideWith(
          (ref) async => const HomePlace(
            id: 'home',
            label: 'Opebi Road',
            point: GeoPoint(latitude: 6.6, longitude: 3.35),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await goTo(
      tester,
      app,
      '${AppRoutes.customerRequestsNew}?categoryId=errands_delivery'
      '&description=Two%20candles',
    );
    return (app, uploads);
  }

  /// A spinner turns while a photo is on its way, so nothing settles.
  Future<void> beat(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> pick(WidgetTester tester) async {
    await tester.ensureVisible(add);
    await beat(tester);
    await tester.tap(add);
    await beat(tester);
    await tester.tap(find.text(l10n.captureFromLibrary));
    await beat(tester);
  }

  Future<void> publish(WidgetTester tester) async {
    await tester.tap(find.text(l10n.createPublish));
    await beat(tester);
  }

  List<JobRequest> posted(TestApp app) => app.database.requests.values
      .where((r) => r.description == 'Two candles')
      .toList();

  testWidgets('up to three go with the request, without the one removed', (
    tester,
  ) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    for (var i = 0; i < 3; i++) {
      await pick(tester);
      uploads.arrive(i);
      await beat(tester);
    }
    expect(photo(3), findsOneWidget);
    // [pick] scrolled the button to the top, and the photos stand above it.
    await tester.ensureVisible(photo(3));
    await beat(tester);
    expect(add, findsNothing, reason: 'three is the most');

    await tester.tap(find.byTooltip(l10n.createPhotoRemove(2)));
    await beat(tester);
    expect(photo(3), findsNothing);
    expect(add, findsOneWidget);

    await publish(tester);
    await settle(tester);
    expect(posted(app).single.status, JobStatus.published);
    expect(posted(app).single.mediaPaths, <String>[
      'user-ada/photo0.jpg',
      'user-ada/photo2.jpg',
    ]);
    await app.dispose(tester);
  });

  testWidgets(
    'one that is not sent says so, and never holds the request back',
    (tester) async {
      final (app, uploads) = await openForm(tester);
      await reveal(tester, add);
      await pick(tester);
      expect(find.text(l10n.createPhotoSending), findsOneWidget);
      uploads.lose(0);
      await beat(tester);
      expect(find.text(l10n.createPhotoNotSent), findsOneWidget);

      // Tried again from the photo itself.
      await tester.tap(photo(1));
      await beat(tester);
      expect(uploads.asked, hasLength(2));
      uploads.lose(1);
      await beat(tester);

      await publish(tester);
      await settle(tester);
      expect(posted(app).single.status, JobStatus.published);
      expect(posted(app).single.mediaPaths, isEmpty);
      await app.dispose(tester);
    },
  );

  testWidgets('posting waits for a photo on its way', (tester) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    await pick(tester);
    await publish(tester);
    expect(posted(app), isEmpty);

    // It does not arrive: the customer hears of it before anything is posted.
    uploads.lose(0);
    await beat(tester);
    expect(posted(app), isEmpty);
    expect(find.text(l10n.createPhotoNotSent), findsWidgets);

    await tester.tap(photo(1));
    await beat(tester);
    await publish(tester);
    expect(posted(app), isEmpty);
    uploads.arrive(1);
    await beat(tester);
    await settle(tester);
    expect(posted(app).single.mediaPaths, <String>['user-ada/photo1.jpg']);
    await app.dispose(tester);
  });

  // The form stays open while posting waits. A pin moved then went out with
  // the address of the spot before when the photo arrived first.
  testWidgets('a pin moved meanwhile is not posted without its address', (
    tester,
  ) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    await pick(tester);
    await publish(tester);
    final locate = find.byKey(const ValueKey<String>('map.useMyLocation'));
    await tester.ensureVisible(locate);
    await beat(tester);
    await tester.tap(locate);
    await tester.pump(const Duration(milliseconds: 100));
    uploads.arrive(0);
    await beat(tester);
    expect(posted(app), isEmpty);

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    await publish(tester);
    await settle(tester);
    final pickup = posted(app).single.pickup;
    expect(pickup.label, '12 Admiralty Way, Lekki Phase 1, Lagos');
    expect(pickup.point, const GeoPoint(latitude: 6.47, longitude: 3.56));
    await app.dispose(tester);
  });

  // What is picked there is not on the form yet. The tap goes on once it is.
  testWidgets('posting waits for what is open over the form as well', (
    tester,
  ) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    await pick(tester);
    await publish(tester);
    await tapOn(
      tester,
      find.byKey(const ValueKey<String>('create.when.schedule')),
    );
    final words = MaterialLocalizations.of(
      tester.element(find.byType(DatePickerDialog)),
    );
    uploads.arrive(0);
    await beat(tester);
    // The day, and then the hour.
    for (final picker in <Type>[DatePickerDialog, TimePickerDialog]) {
      expect(find.byType(picker), findsOneWidget);
      expect(posted(app), isEmpty);
      if (picker == DatePickerDialog) {
        await tester.tap(find.byTooltip(words.nextMonthTooltip));
        await beat(tester);
        await tester.tap(find.text('15'));
        await beat(tester);
      }
      await tester.tap(find.text(words.okButtonLabel));
      await beat(tester);
    }
    await settle(tester);
    expect(posted(app).single.scheduledAt?.day, 15);
    expect(posted(app).single.mediaPaths, <String>['user-ada/photo0.jpg']);
    await app.dispose(tester);
  });

  testWidgets('a photo looked at while it is on its way is no reason not to '
      'post', (tester) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    await pick(tester);
    await publish(tester);
    await tester.tap(photo(1));
    await beat(tester);
    final viewer = find.byType(InteractiveViewer);
    expect(viewer, findsOneWidget);
    uploads.arrive(0);
    await beat(tester);
    Navigator.of(tester.element(viewer)).pop();
    await settle(tester);
    expect(posted(app).single.status, JobStatus.published);
    expect(posted(app).single.mediaPaths, <String>['user-ada/photo0.jpg']);
    await app.dispose(tester);
  });

  testWidgets('a photo that takes too long can be taken off while posting', (
    tester,
  ) async {
    final (app, uploads) = await openForm(tester);
    await reveal(tester, add);
    await pick(tester);
    await publish(tester);
    expect(posted(app), isEmpty);
    await tester.tap(find.byTooltip(l10n.createPhotoRemove(1)));
    await beat(tester);
    await settle(tester);
    expect(posted(app).single.status, JobStatus.published);
    expect(posted(app).single.mediaPaths, isEmpty);
    uploads.arrive(0);
    await beat(tester);
    await app.dispose(tester);
  });
}
