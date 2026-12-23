import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/maps.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/fake_google_map.dart';
import '../support/harness.dart';

/// A phone at [point], or one that refuses to say, and how often it was
/// asked: asking shows the system prompt.
class _Phone implements DeviceLocation {
  _Phone([this.point]);

  final GeoPoint? point;
  int asked = 0;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    asked++;
    final p = point;
    return p == null
        ? const LocationReading.missing('location_denied')
        : LocationReading.fix(p);
  }

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => null;

  @override
  Future<bool> openSettings() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Finds the address of a spot after [takes], or never when that is null.
class _SlowPlaces extends MockPlacesRepository {
  _SlowPlaces(super.db, super.behavior, this.takes);

  final Duration? takes;

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async {
    final wait = takes;
    if (wait == null) return Completer<String?>().future;
    await Future<void>.delayed(wait);
    return super.reverseGeocode(point, language: language);
  }
}

/// The home address step (owner, 2026-12-22): the map is there from the
/// start, and an address that was typed and found is enough to save.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  Finder key(String name) => find.byKey(ValueKey<String>(name));
  bool canSave(WidgetTester tester) =>
      tester.widget<SButton>(key('address.save')).onPressed != null;
  String field(WidgetTester tester) =>
      tester.widget<TextField>(key('address.label')).controller!.text;

  Future<TestApp> atAddressStep(
    WidgetTester tester, {
    _Phone? phone,
    bool maps = false,
    double textScale = 1,
    Size size = kPhoneSize,
    _SlowPlaces Function(MockDatabase, MockBehavior)? places,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'address_prompt_seen': false},
      textScale: textScale,
      size: size,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(phone ?? _Phone()),
        if (maps) appConfigProvider.overrideWithValue(mapsConfig),
        if (places != null)
          placesRepositoryProvider.overrideWith(
            (Ref ref) => places(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
      ],
    );
    await signInThroughUi(tester);
    expect(find.text(l10n.addressTitle), findsOneWidget);
    return app;
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(key('map.search'), text);
    await tap(tester, key('map.search.go'));
  }

  testWidgets('opens on the map of the country, which is not an address yet', (
    tester,
  ) async {
    final map = FakeGoogleMap(tester);
    final app = await atAddressStep(tester, maps: true);
    expect(map.openedAt, defaultMapStart('NG').centre);
    await map.rest(map.openedAt);
    await settle(tester);
    expect(canSave(tester), isFalse);
    expect(key('address.label'), findsNothing);

    await map.dragTo(const GeoPoint(latitude: 6.45, longitude: 3.43));
    // The address there is looked up once the map has stayed put.
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(field(tester), '12 Admiralty Way, Lekki Phase 1, Lagos');
    await tap(tester, key('address.save'));
    expect(
      app.database.homePlaces[app.behavior.currentUserId]!.point.longitude,
      3.43,
    );
    await app.dispose(tester);
  });

  testWidgets('an address that was typed and found is saved without the phone '
      'being asked where it is', (tester) async {
    final phone = _Phone();
    final app = await atAddressStep(tester, phone: phone);
    expect(canSave(tester), isFalse);
    await search(tester, '3 bourdillon road');
    expect(field(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    // The gate, the landmark: whatever a map does not know.
    await tester.enterText(
      key('address.label'),
      '3 Bourdillon Road, Ikoyi, Lagos, blue gate',
    );
    await settle(tester);
    await tap(tester, key('address.save'));

    expect(key('home.newRequest'), findsOneWidget);
    final saved = app.database.homePlaces[app.behavior.currentUserId]!;
    expect(saved.label, '3 Bourdillon Road, Ikoyi, Lagos, blue gate');
    expect(saved.point, const GeoPoint(latitude: 6.45, longitude: 3.43));
    expect(phone.asked, 0);
    await app.dispose(tester);
  });

  testWidgets('nothing found leaves nothing to save, and Not now goes on', (
    tester,
  ) async {
    final app = await atAddressStep(tester);
    await search(tester, 'Nowhere Street');
    expect(find.text(l10n.mapSearchNothing), findsOneWidget);
    expect(canSave(tester), isFalse);
    await tap(tester, key('address.skip'));
    expect(key('home.newRequest'), findsOneWidget);
    expect(app.database.homePlaces, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('a spot with no street address asks for one to be typed', (
    tester,
  ) async {
    final app = await atAddressStep(
      tester,
      phone: _Phone(const GeoPoint(latitude: 6.4459, longitude: 3.4750)),
    );
    app.behavior.geocodingAvailable = false;
    await tap(tester, key('map.useMyLocation'));
    expect(find.text(l10n.addressNoStreet), findsOneWidget);
    expect(canSave(tester), isFalse);
    await tester.enterText(key('address.label'), 'By the clinic, Lekki');
    await settle(tester);
    expect(find.text(l10n.addressNoStreet), findsNothing);
    // Nobody but them can say that the pin is there.
    expect(find.text(l10n.addressPinCheck), findsOneWidget);
    expect(canSave(tester), isTrue);
    await app.dispose(tester);
  });

  // At work on the day they sign up, somebody taps "Use my location" and types
  // their home over the address there. The pin stayed at work without a word,
  // and every errand from home started at it.
  testWidgets('a home typed over the address of another place says where the '
      'pin is', (tester) async {
    const work = '12 Admiralty Way, Lekki Phase 1, Lagos';
    final app = await atAddressStep(
      tester,
      phone: _Phone(const GeoPoint(latitude: 6.4459, longitude: 3.4750)),
    );
    await tap(tester, key('map.useMyLocation'));
    expect(field(tester), work);
    // More about the same place names no other.
    await tester.enterText(key('address.label'), '$work, blue gate');
    await settle(tester);
    expect(key('address.pinNotice'), findsNothing);

    await tester.enterText(key('address.label'), '9 Herbert Macaulay Way');
    await settle(tester);
    expect(find.text(l10n.addressPinIsAt(work)), findsOneWidget);
    // It is for them to say: the map may know the street by another name.
    expect(canSave(tester), isTrue);

    await search(tester, '3 bourdillon road');
    expect(field(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    expect(key('address.pinNotice'), findsNothing);
    await app.dispose(tester);
  });

  // An errand starts from the saved pair, so an address kept beside another
  // spot's pin sends the provider to the wrong place.
  group('an address is never saved for a pin that has left it', () {
    const searched = '3 Bourdillon Road, Ikoyi, Lagos';
    const lookedUp = '12 Admiralty Way, Lekki Phase 1, Lagos';
    // Where the search puts the pin, and about 5 km from there.
    const bourdillon = GeoPoint(latitude: 6.45, longitude: 3.43);
    const lekki = GeoPoint(latitude: 6.45, longitude: 3.48);
    const ajah = GeoPoint(latitude: 6.47, longitude: 3.56);
    HomePlace saved(TestApp app) =>
        app.database.homePlaces[app.behavior.currentUserId]!;

    testWidgets('one from the profile makes way for the address of the new '
        'spot', (tester) async {
      final app = await atAddressStep(tester, phone: _Phone(bourdillon));
      await tap(tester, key('address.skip'));
      app.database.homePlaces[app.behavior.currentUserId] = const HomePlace(
        id: 'place-1',
        label: '9 Herbert Macaulay Way, Yaba, Lagos',
        point: GeoPoint(latitude: 6.51, longitude: 3.37),
      );
      app.container.invalidate(homePlaceProvider);
      app.container.read(routerProvider).go(AppRoutes.customerProfile);
      await settle(tester);
      app.container
          .read(routerProvider)
          .go('${AppRoutes.setupAddress}?from=profile');
      await settle(tester);
      expect(field(tester), '9 Herbert Macaulay Way, Yaba, Lagos');

      await tap(tester, key('map.useMyLocation'));
      expect(field(tester), lookedUp);
      await tap(tester, key('address.save'));
      expect(saved(app).label, lookedUp);
      expect(saved(app).point, bourdillon);
      await app.dispose(tester);
    });

    testWidgets('there is no saving it while the new one is on its way', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester);
      final app = await atAddressStep(tester, maps: true);
      await search(tester, '3 bourdillon road');
      expect(canSave(tester), isTrue);

      await map.dragTo(lekki);
      expect(field(tester), searched);
      expect(canSave(tester), isFalse);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(field(tester), lookedUp);
      await tap(tester, key('address.save'));
      expect(saved(app).label, lookedUp);
      expect(saved(app).point, lekki);
      await app.dispose(tester);
    });

    testWidgets('with no address found there, it goes and one is asked for', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester);
      final app = await atAddressStep(tester, maps: true);
      await search(tester, '3 bourdillon road');
      app.behavior.geocodingAvailable = false;
      await map.dragTo(lekki);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(field(tester), isEmpty);
      expect(find.text(l10n.addressNoStreet), findsOneWidget);
      expect(canSave(tester), isFalse);

      // What the person types is theirs, wherever the pin goes next.
      await tester.enterText(key('address.label'), 'By the clinic, Ajah');
      await settle(tester);
      app.behavior.geocodingAvailable = true;
      await map.dragTo(ajah);
      expect(canSave(tester), isFalse);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(field(tester), 'By the clinic, Ajah');
      expect(find.text(l10n.addressPinIsAt(lookedUp)), findsOneWidget);
      await tap(tester, key('address.save'));
      expect(saved(app).label, 'By the clinic, Ajah');
      expect(saved(app).point, ajah);
      await app.dispose(tester);
    });

    testWidgets('a pin put back where it was keeps it', (tester) async {
      final map = FakeGoogleMap(tester);
      final app = await atAddressStep(tester, maps: true);
      await search(tester, '3 bourdillon road');
      await map.dragTo(lekki);
      expect(canSave(tester), isFalse);
      await map.dragTo(bourdillon);
      expect(canSave(tester), isTrue);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(field(tester), searched);
      expect(canSave(tester), isTrue);
      await app.dispose(tester);
    });

    testWidgets('an answer for the spot before does not end the wait', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester);
      final app = await atAddressStep(
        tester,
        maps: true,
        places: (db, behavior) =>
            _SlowPlaces(db, behavior, const Duration(milliseconds: 500)),
      );
      await search(tester, '3 bourdillon road');
      await map.dragTo(lekki);
      await tester.pump(const Duration(milliseconds: 1300));
      await map.dragTo(ajah);
      // The one for Lekki comes; the pin is in Ajah.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(canSave(tester), isFalse);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 600));
      await settle(tester);
      expect(canSave(tester), isTrue);
      await app.dispose(tester);
    });

    testWidgets('and one that never comes is not waited for', (tester) async {
      final map = FakeGoogleMap(tester);
      final app = await atAddressStep(
        tester,
        maps: true,
        places: (db, behavior) => _SlowPlaces(db, behavior, null),
      );
      await search(tester, '3 bourdillon road');
      await map.dragTo(lekki);
      await tester.pump(const Duration(seconds: 2));
      expect(canSave(tester), isFalse);
      expect(find.text(l10n.addressNoStreet), findsNothing);
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
      expect(field(tester), isEmpty);
      expect(find.text(l10n.addressNoStreet), findsOneWidget);
      await app.dispose(tester);
    });
  });

  // The field keeps what somebody typed when they move the pin. A search is
  // another matter: the new pin was saved under the old address.
  testWidgets('searching for a new address replaces the saved one', (
    tester,
  ) async {
    final app = await atAddressStep(tester);
    final me = app.behavior.currentUserId;
    await tap(tester, key('address.skip'));
    await app.run(
      tester,
      () => app.container
          .read(placesRepositoryProvider)
          .setHomePlace(
            'My old flat, Yaba',
            const GeoPoint(latitude: 6.51, longitude: 3.37),
            idempotencyKey: 'key-home-0000000001',
          ),
    );
    app.container.invalidate(homePlaceProvider);
    app.container.read(routerProvider).go(AppRoutes.customerProfile);
    await settle(tester);
    app.container
        .read(routerProvider)
        .go('${AppRoutes.setupAddress}?from=profile');
    await settle(tester);
    expect(field(tester), 'My old flat, Yaba');
    expect(canSave(tester), isTrue);
    // Moved house, and only the words were changed.
    await tester.enterText(key('address.label'), 'My new flat, Ikoyi');
    await settle(tester);
    expect(find.text(l10n.addressPinIsAt('My old flat, Yaba')), findsOneWidget);

    await search(tester, '3 bourdillon road');
    expect(field(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    await tap(tester, key('address.save'));
    expect(
      app.database.homePlaces[me]!.label,
      '3 Bourdillon Road, Ikoyi, Lagos',
    );
    expect(app.database.homePlaces[me]!.point.latitude, 6.45);
    await app.dispose(tester);
  });

  testWidgets('holds together at 2x text on a small phone', (tester) async {
    FakeGoogleMap(tester);
    final app = await atAddressStep(
      tester,
      maps: true,
      textScale: 2,
      size: const Size(360, 640),
    );
    await search(tester, '3 bourdillon road');
    expect(tester.takeException(), isNull);
    // The way on is in sight without scrolling for it.
    expect(tester.getRect(key('address.save')).bottom, lessThan(640));
    expect(tester.getRect(key('address.skip')).bottom, lessThanOrEqualTo(640));
    await app.dispose(tester);
  });
}
