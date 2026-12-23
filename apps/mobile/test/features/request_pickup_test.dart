import 'package:flutter/material.dart';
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

/// A phone at [point] that takes a second to say so. [lastKnown] is where it
/// last was, which it says without being asked for more.
class _Phone implements DeviceLocation {
  const _Phone(this.point, {this.lastKnown});

  final GeoPoint point;
  final GeoPoint? lastKnown;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    await Future<void>.delayed(const Duration(seconds: 1));
    return LocationReading.fix(point);
  }

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => lastKnown;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Knows the town of a spot and nothing more.
class _TownOnly extends MockPlacesRepository {
  _TownOnly(super.db, super.behavior);

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async =>
      'Lagos';
}

/// The pickup of a new errand: the address in the field is the pin's, or one
/// the customer typed. The provider is sent both.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const home = '9 Herbert Macaulay Way, Yaba, Lagos';
  const lookedUp = '12 Admiralty Way, Lekki Phase 1, Lagos';
  const lekki = GeoPoint(latitude: 6.45, longitude: 3.48);
  const ajah = GeoPoint(latitude: 6.47, longitude: 3.56);
  final field = find.byWidgetPredicate(
    (Widget w) => w is STextField && w.label == l10n.createPickupLabel,
    skipOffstage: false,
  );
  final noStreet = find.text(l10n.addressNoStreet, skipOffstage: false);
  final stillAtHome = find.text(l10n.createPinStillAtHome, skipOffstage: false);
  final elsewhere = find.text(
    l10n.createPinIsAt(lookedUp),
    skipOffstage: false,
  );
  final checkPin = find.text(l10n.createPinCheck, skipOffstage: false);
  final pickupMap = find.byType(PickupMap, skipOffstage: false);

  String pickup(WidgetTester tester) =>
      tester.widget<STextField>(field).controller!.text;

  bool canPost(WidgetTester tester) =>
      tester
          .widget<SButton>(
            find.ancestor(
              of: find.text(l10n.createPublish),
              matching: find.byType(SButton),
            ),
          )
          .onPressed !=
      null;

  Future<void> type(WidgetTester tester, String text) async {
    await tester.ensureVisible(field);
    await settle(tester);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      text,
    );
    await settle(tester);
  }

  Future<void> search(WidgetTester tester, String text) async {
    final box = find.byKey(const ValueKey<String>('map.search'));
    await tester.ensureVisible(box);
    await settle(tester);
    await tester.enterText(box, text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  Future<void> answered(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
  }

  /// On to the last questions of the form. How long it is shows only at the
  /// end of it.
  Future<void> scrollOn(WidgetTester tester) async {
    final form = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    for (var i = 0; i < 10 && form.pixels < form.maxScrollExtent; i++) {
      form.jumpTo(form.maxScrollExtent);
      await tester.pump();
    }
  }

  Future<void> scrollBack(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      field,
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
  }

  /// An errand ready to post, with the pickup at home, or [lastKnown] for
  /// somebody who has not saved one. With [far], one with a drop-off on a
  /// small phone: its last questions are far enough from the map for the list
  /// to drop it. [named] is a pickup handed over with it. No address is found
  /// anywhere without [geocoding].
  Future<(TestApp, FakeGoogleMap)> newErrand(
    WidgetTester tester, {
    bool far = false,
    String? named,
    GeoPoint? lastKnown,
    bool geocoding = true,
    bool townOnly = false,
  }) async {
    final map = FakeGoogleMap(tester);
    final app = await TestApp.pump(
      tester,
      size: far ? const Size(360, 640) : kPhoneSize,
      overrides: <Override>[
        appConfigProvider.overrideWithValue(mapsConfig),
        deviceLocationProvider.overrideWithValue(
          _Phone(ajah, lastKnown: lastKnown),
        ),
        if (townOnly)
          placesRepositoryProvider.overrideWith(
            (ref) => _TownOnly(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
      ],
    );
    app.behavior.geocodingAvailable = geocoding;
    if (lastKnown == null) {
      app.database.homePlaces[app.behavior.currentUserId] = const HomePlace(
        id: 'place-1',
        label: home,
        point: GeoPoint(latitude: 6.51, longitude: 3.37),
      );
    }
    await signInThroughUi(tester);
    app.container
        .read(routerProvider)
        .go(
          Uri(
            path: AppRoutes.customerRequestsNew,
            queryParameters: <String, String>{
              'categoryId': 'errands_delivery',
              'description': 'Collect a parcel',
              if (far) 'destination': 'Ikeja City Mall',
              'pickup': ?named,
            },
          ).toString(),
        );
    await settle(tester);
    await tester.scrollUntilVisible(
      field,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await settle(tester);
    expect(pickup(tester), named ?? (lastKnown == null ? home : lookedUp));
    expect(canPost(tester), isTrue);
    return (app, map);
  }

  testWidgets('it is not posted while the address of a moved pin is on its '
      'way', (tester) async {
    final (app, map) = await newErrand(tester);
    await map.dragTo(lekki);
    expect(pickup(tester), home);
    expect(canPost(tester), isFalse);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });

  testWidgets('nor while the phone is finding out where it is', (tester) async {
    final (app, _) = await newErrand(tester);
    final here = find.byKey(const ValueKey<String>('map.useMyLocation'));
    await tester.ensureVisible(here);
    await settle(tester);
    await tester.tap(here);
    await tester.pump();
    expect(pickup(tester), home);
    expect(canPost(tester), isFalse);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });

  testWidgets('the form stays when the services cannot be read again', (
    tester,
  ) async {
    final (app, map) = await newErrand(tester);
    final shown = tester.state(pickupMap);
    app.behavior.offline = true;
    app.container.invalidate(categoriesProvider);
    await map.dragTo(lekki);
    await answered(tester);
    expect(find.byType(SErrorState), findsNothing);
    expect(tester.state(pickupMap), same(shown));
    await type(tester, 'The blue gate by the clinic');
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });

  testWidgets('where no address is found, the home address goes and one is '
      'asked for', (tester) async {
    final (app, map) = await newErrand(tester);
    app.behavior.geocodingAvailable = false;
    await map.dragTo(lekki);
    final shown = tester.state(pickupMap);
    await answered(tester);
    expect(pickup(tester), isEmpty);
    expect(noStreet, findsOneWidget);
    expect(canPost(tester), isFalse);
    // The line above it does not load the map again.
    expect(tester.state(pickupMap), same(shown));

    app.behavior.geocodingAvailable = true;
    await map.dragTo(ajah);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(canPost(tester), isTrue);
    // Cleared by hand: an address was found here, so nothing says otherwise.
    await type(tester, '');
    expect(noStreet, findsNothing);
    await app.dispose(tester);
  });

  // A map on the move can say so before the page has drawn the point it was
  // just handed. That point then passed for one from outside, which brings its
  // own address: the one on its way was dropped, and the old address could be
  // posted with the new pin.
  testWidgets('a map moved on at once still gets the address of its pin', (
    tester,
  ) async {
    final (app, map) = await newErrand(tester);
    map.sentTo.clear();
    await map.dragTo(lekki, onTo: ajah);
    expect(canPost(tester), isFalse);
    // Nor is it pulled back from under the customer's finger.
    expect(map.sentTo, isEmpty);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(tester.widget<PickupMap>(pickupMap).point, lekki);
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });

  testWidgets("and so does one on its way to the phone's position", (
    tester,
  ) async {
    final (app, map) = await newErrand(tester);
    // Longer than it takes to draw the page.
    app.behavior.latency = const Duration(milliseconds: 300);
    map
      ..sentTo.clear()
      ..passes = const GeoPoint(latitude: 6.49, longitude: 3.46);
    final locate = find.byKey(const ValueKey<String>('map.useMyLocation'));
    await tester.ensureVisible(locate);
    await tester.pump();
    await tester.tap(locate);
    await tester.pump();
    // The phone has said where it is; the address there is still to come.
    await tester.pump(const Duration(seconds: 1));
    expect(canPost(tester), isFalse);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(tester.widget<PickupMap>(pickupMap).point, ajah);
    expect(canPost(tester), isTrue);
    expect(map.sentTo, <GeoPoint>[ajah]);
    await app.dispose(tester);
  });

  // The form is a list. What was asked for went with the map when that was
  // scrolled away, and Post waited for it for good.
  testWidgets('somebody who scrolls on while it is on its way still gets it', (
    tester,
  ) async {
    final (app, map) = await newErrand(tester, far: true);
    await map.dragTo(lekki);
    await scrollOn(tester);
    expect(canPost(tester), isFalse);
    await answered(tester);
    expect(canPost(tester), isTrue);
    // Kept for the answer, and no longer.
    expect(pickupMap, findsNothing);
    await scrollBack(tester);
    expect(pickup(tester), lookedUp);
    expect(tester.widget<PickupMap>(pickupMap).point, lekki);
    await app.dispose(tester);
  });

  testWidgets("and the phone's position, when that was asked for", (
    tester,
  ) async {
    final (app, _) = await newErrand(tester, far: true);
    final locate = find.byKey(const ValueKey<String>('map.useMyLocation'));
    await tester.ensureVisible(locate);
    await tester.pump();
    await tester.tap(locate);
    await tester.pump();
    await scrollOn(tester);
    // The ink of the button just tapped holds on to the map too, for less
    // time than a phone needs to say where it is.
    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    await answered(tester);
    expect(canPost(tester), isTrue);
    expect(pickupMap, findsNothing);
    await scrollBack(tester);
    expect(pickup(tester), lookedUp);
    expect(tester.widget<PickupMap>(pickupMap).point, ajah);
    await app.dispose(tester);
  });

  testWidgets('and the place that was searched for', (tester) async {
    final (app, _) = await newErrand(tester, far: true);
    app.behavior.latency = const Duration(seconds: 1);
    final box = find.byKey(const ValueKey<String>('map.search'));
    await tester.ensureVisible(box);
    await tester.pump();
    await tester.enterText(box, 'Bourdillon Road');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await scrollOn(tester);
    // Until it is found the pin is somewhere else.
    expect(canPost(tester), isFalse);
    await answered(tester);
    expect(canPost(tester), isTrue);
    expect(pickupMap, findsNothing);
    await scrollBack(tester);
    expect(pickup(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    expect(
      tester.widget<PickupMap>(pickupMap).point,
      const GeoPoint(latitude: 6.45, longitude: 3.43),
    );
    await app.dispose(tester);
  });

  testWidgets('one the customer typed stays, wherever the pin goes', (
    tester,
  ) async {
    final (app, map) = await newErrand(tester);
    await type(tester, 'The blue gate by the clinic');
    app.behavior.geocodingAvailable = false;
    await map.dragTo(lekki);
    // Whether the two agree is known once the pin has its address, or none.
    expect(canPost(tester), isFalse);
    expect(checkPin, findsNothing);
    await answered(tester);
    expect(pickup(tester), 'The blue gate by the clinic');
    expect(noStreet, findsNothing);
    expect(checkPin, findsOneWidget);
    expect(canPost(tester), isTrue);
    // Brought back home, it is said to be there, address or none.
    await map.dragTo(const GeoPoint(latitude: 6.51, longitude: 3.37));
    await answered(tester);
    expect(stillAtHome, findsOneWidget);
    expect(checkPin, findsNothing);
    await app.dispose(tester);
  });

  // The provider goes to the pin. Somebody who typed another place and never
  // touched the map sent them to the customer's home without a word.
  testWidgets('another place typed over the home address says that the pin is '
      'still at home', (tester) async {
    final (app, map) = await newErrand(tester);
    expect(stillAtHome, findsNothing);
    // Which flat it is does not make it another place.
    await type(tester, 'Flat 3, $home');
    expect(stillAtHome, findsNothing);
    await type(tester, 'Balogun Market, gate 2');
    expect(stillAtHome, findsOneWidget);
    // A phone's map comes to rest a hair beside where it was put.
    final GeoPoint(:latitude, :longitude) = tester
        .widget<PickupMap>(pickupMap)
        .point!;
    await map.rest(
      GeoPoint(latitude: latitude + 1e-6, longitude: longitude - 1e-6),
    );
    expect(
      tester.widget<PickupMap>(pickupMap).point!.latitude,
      isNot(latitude),
    );
    await answered(tester);
    expect(stillAtHome, findsOneWidget);
    // Moved off, it says where it is now: it may be there only because the
    // map was in the way of somebody scrolling on.
    await map.dragTo(lekki);
    expect(stillAtHome, findsNothing);
    await answered(tester);
    expect(stillAtHome, findsNothing);
    expect(elsewhere, findsOneWidget);
    expect(pickup(tester), 'Balogun Market, gate 2');
    // Where no address is found, there is none to name.
    app.behavior.geocodingAvailable = false;
    await map.dragTo(ajah);
    await answered(tester);
    expect(elsewhere, findsNothing);
    expect(checkPin, findsOneWidget);
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });

  // Without a saved home the pin starts where the phone last was.
  testWidgets('another place than where the phone is says where the pin is', (
    tester,
  ) async {
    final (app, _) = await newErrand(tester, lastKnown: lekki);
    expect(elsewhere, findsNothing);
    await type(tester, 'Flat 3, $lookedUp');
    expect(elsewhere, findsNothing);
    await type(tester, 'Balogun Market, gate 2');
    expect(elsewhere, findsOneWidget);
    expect(stillAtHome, findsNothing);
    await search(tester, 'Bourdillon Road');
    expect(pickup(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    expect(elsewhere, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('and so does one handed over by Ask Suskii', (tester) async {
    final (app, _) = await newErrand(
      tester,
      named: 'Balogun Market',
      lastKnown: lekki,
    );
    expect(tester.widget<PickupMap>(pickupMap).point, lekki);
    expect(elsewhere, findsOneWidget);
    await app.dispose(tester);
  });

  // The hourly allowance, no network, or a spot no street is near: the pin
  // and the place may be far apart, and nobody but the customer can say so.
  testWidgets('where the map has no address for the pin, it is for the '
      'customer to check', (tester) async {
    final (app, map) = await newErrand(
      tester,
      named: 'Balogun Market',
      lastKnown: lekki,
      geocoding: false,
    );
    expect(checkPin, findsOneWidget);
    expect(elsewhere, findsNothing);
    expect(canPost(tester), isTrue);
    app.behavior.geocodingAvailable = true;
    await map.dragTo(ajah);
    await answered(tester);
    expect(checkPin, findsNothing);
    expect(elsewhere, findsOneWidget);
    await app.dispose(tester);
  });

  // "Balogun Market, Lagos" has the town in it wherever in Lagos the pin is.
  testWidgets('a town is no address of the pin either', (tester) async {
    final (app, map) = await newErrand(tester, townOnly: true);
    await map.dragTo(lekki);
    await answered(tester);
    expect(pickup(tester), 'Lagos');
    expect(checkPin, findsNothing);
    await type(tester, 'Balogun Market, Lagos');
    expect(checkPin, findsOneWidget);
    await app.dispose(tester);
  });

  // The map calls the home by its street, which is not the name it was saved
  // under and not another place either.
  testWidgets('a pin brought back home, with the address found there, is at '
      'the right place', (tester) async {
    final (app, map) = await newErrand(tester);
    final atHome = tester.widget<PickupMap>(pickupMap).point!;
    await map.dragTo(lekki);
    await answered(tester);
    await map.dragTo(atHome);
    await answered(tester);
    expect(pickup(tester), lookedUp);
    expect(stillAtHome, findsNothing);
    await type(tester, 'Balogun Market, gate 2');
    expect(stillAtHome, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a pickup handed over by Ask Suskii says so from the start', (
    tester,
  ) async {
    final (app, _) = await newErrand(tester, named: 'Balogun Market');
    expect(stillAtHome, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('an address searched for is the pickup, and its pin with it', (
    tester,
  ) async {
    final (app, _) = await newErrand(tester);
    await type(tester, 'Balogun Market');
    await search(tester, 'Bourdillon Road');
    expect(pickup(tester), '3 Bourdillon Road, Ikoyi, Lagos');
    expect(
      tester.widget<PickupMap>(pickupMap).point,
      const GeoPoint(latitude: 6.45, longitude: 3.43),
    );
    expect(stillAtHome, findsNothing);
    expect(canPost(tester), isTrue);
    await app.dispose(tester);
  });
}
