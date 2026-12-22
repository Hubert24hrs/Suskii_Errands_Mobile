import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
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
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'address_prompt_seen': false},
      textScale: textScale,
      size: size,
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(phone ?? _Phone()),
        if (maps) appConfigProvider.overrideWithValue(mapsConfig),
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
    expect(canSave(tester), isTrue);
    await app.dispose(tester);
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
