import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/maps.dart';
import 'package:suskii_mobile/app/providers.dart';

import '../support/fake_google_map.dart';

const _lekki = FoundAddress(
  label: '12 Admiralty Way, Lekki Phase 1, Lagos',
  point: GeoPoint(latitude: 6.4459, longitude: 3.4750),
);
const _wuse = GeoPoint(latitude: 9.0770, longitude: 7.4720);

/// Answers each search when the test says so, and names every spot 'near by'.
class _Places implements PlacesRepository {
  final List<(String, String, String?)> searches =
      <(String, String, String?)>[];
  final List<Completer<FoundAddress?>> answers = <Completer<FoundAddress?>>[];
  final List<GeoPoint> lookedUp = <GeoPoint>[];

  @override
  Future<FoundAddress?> searchAddress(
    String text, {
    required String countryCode,
    String? language,
  }) {
    searches.add((text, countryCode, language));
    final answer = Completer<FoundAddress?>();
    answers.add(answer);
    return answer.future;
  }

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async {
    lookedUp.add(point);
    return 'near by';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A phone whose position comes when the test says so.
class _Phone implements DeviceLocation {
  final List<Completer<LocationReading>> readings =
      <Completer<LocationReading>>[];

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) {
    final reading = Completer<LocationReading>();
    readings.add(reading);
    return reading.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const CountryPack _nigeria = CountryPack(
  countryCode: 'NG',
  status: CountryStatus.live,
  currencyCode: 'NGN',
  supportedLanguages: <String>['en'],
  defaultLanguage: 'en',
  launchCities: <String>['Lagos'],
  emergencyNumbers: <EmergencyNumber>[],
  offerTtlSeconds: 600,
  maxNegotiationRounds: 5,
);

/// The address search above the pickup map (owner, 2026-12-22): it asks when
/// told to and not before, and moves the pin only to a place it found.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const box = ValueKey<String>('map.search');
  const go = ValueKey<String>('map.search.go');
  const locate = ValueKey<String>('map.useMyLocation');

  late _Places places;
  late _Phone phone;
  late GeoPoint? point;
  late List<String> addresses;

  /// What the page heard, in order.
  late List<String> heard;

  /// Whether the page still has its map.
  late bool shown;

  void rebuild(WidgetTester tester) =>
      tester.element(find.byType(StatefulBuilder)).markNeedsBuild();

  Future<void> pumpMap(
    WidgetTester tester, {
    GeoPoint? at,
    bool maps = false,
    String? countryCode,
    bool showSearch = true,
  }) async {
    places = _Places();
    phone = _Phone();
    point = at;
    addresses = <String>[];
    heard = <String>[];
    shown = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (maps) appConfigProvider.overrideWithValue(mapsConfig),
          placesRepositoryProvider.overrideWithValue(places),
          deviceLocationProvider.overrideWithValue(phone),
          bootstrapProvider.overrideWith(
            (ref) => AppBootstrap(
              countryPack: _nigeria,
              featureFlags: const <String, bool>{},
              voiceLanguages: const <String, bool>{},
              minSupportedAppVersion: '0.0.0',
              unreadNotifications: 0,
              serverTime: DateTime.utc(2026, 12, 22),
            ),
          ),
        ],
        child: MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) => !shown
                    ? const SizedBox.shrink()
                    : PickupMap(
                        point: point,
                        showSearch: showSearch,
                        countryCode: countryCode,
                        onChanged: (GeoPoint p) {
                          heard.add('pin');
                          setState(() => point = p);
                        },
                        onAddress: (String address) {
                          heard.add('address');
                          addresses.add(address);
                        },
                        onNoAddress: (_) => heard.add('no address'),
                        onWaiting: (bool waiting) =>
                            heard.add(waiting ? 'waiting' : 'done'),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(box), text);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byKey(go), findsOneWidget);
    await tester.tap(find.byKey(go));
    await tester.pump();
  }

  Future<void> answer(WidgetTester tester, FoundAddress? found) async {
    places.answers.last.complete(found);
    await tester.pump();
    await tester.pump();
  }

  String? note(WidgetTester tester) {
    final finder = find.byKey(const ValueKey<String>('map.search.note'));
    return finder.evaluate().isEmpty ? null : tester.widget<Text>(finder).data;
  }

  testWidgets('is only there where a page asks for it', (tester) async {
    await pumpMap(tester, showSearch: false);
    expect(find.byKey(box), findsNothing);
    expect(find.byKey(const ValueKey<String>('map.fallback')), findsOneWidget);
  });

  testWidgets('asks nothing while the address is typed, and once when search '
      'is pressed, with no location permission and no maps key', (
    tester,
  ) async {
    await pumpMap(tester);
    await tester.enterText(find.byKey(box), '12 Admiralty Way, Lek');
    await tester.pump(const Duration(seconds: 5));
    expect(places.searches, isEmpty);

    await search(tester, ' 12 Admiralty Way,  Lekki ');
    expect(places.searches, <(String, String, String?)>[
      ('12 Admiralty Way, Lekki', 'NG', 'en'),
    ]);
    // Under way: there is no second search to press.
    expect(find.byKey(go), findsNothing);
    expect(point, isNull);

    await answer(tester, _lekki);
    expect(point, _lekki.point);
    expect(addresses, <String>[_lekki.label]);
    expect(note(tester), l10n.mapSearchFound(_lekki.label));
    expect(find.text(l10n.mapPickupSet), findsOneWidget);
    expect(places.lookedUp, isEmpty);
    expect(phone.readings, isEmpty);
  });

  testWidgets("the keyboard's search key asks too, in the country the page "
      'names', (tester) async {
    await pumpMap(tester, countryCode: 'RW');
    await tester.enterText(find.byKey(box), 'KN 3 Rd');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(places.searches.single.$2, 'RW');
    await answer(tester, null);
  });

  testWidgets('nothing found says so and leaves the pin where it was', (
    tester,
  ) async {
    await pumpMap(tester, at: _wuse);
    await search(tester, 'Nowhere Street');
    await answer(tester, null);
    expect(point, _wuse);
    expect(addresses, isEmpty);
    expect(note(tester), l10n.mapSearchNothing);

    // Typing again is starting again.
    await tester.enterText(find.byKey(box), 'Nowhere Street, Abuja');
    await tester.pump();
    expect(note(tester), isNull);
  });

  testWidgets('too little to look for is not looked for', (tester) async {
    await pumpMap(tester);
    for (final typed in <String>['', ' 12 ']) {
      await search(tester, typed);
      expect(note(tester), l10n.mapSearchTooShort);
    }
    expect(places.searches, isEmpty);
  });

  testWidgets('a search that cannot be made says why', (tester) async {
    await pumpMap(tester, at: _wuse);
    for (final (String code, String words) in <(String, String)>[
      (ErrorCodes.network, l10n.errNetwork),
      (ErrorCodes.rateLimited, l10n.mapSearchTooMany),
      (ErrorCodes.featureUnavailable, l10n.mapSearchUnavailable),
    ]) {
      await search(tester, '12 Admiralty Way');
      places.answers.last.completeError(AppError(code));
      await tester.pump();
      await tester.pump();
      expect(note(tester), words, reason: code);
    }
    expect(point, _wuse);
  });

  // A page sends the pin and its address together: posted while a place was
  // being looked for, an errand started at the spot before.
  testWidgets('a search under way is waited for, until the page has the place '
      'or there is none', (tester) async {
    await pumpMap(tester, at: _wuse);
    await search(tester, '12 Admiralty Way');
    expect(heard, <String>['waiting']);
    await answer(tester, _lekki);
    expect(heard, <String>['waiting', 'pin', 'address', 'done']);

    heard.clear();
    await search(tester, 'Nowhere Street');
    await answer(tester, null);
    expect(heard, <String>['waiting', 'done']);

    // One that never comes is not waited for.
    heard.clear();
    await search(tester, 'Aminu Kano Crescent');
    await tester.pump(const Duration(seconds: 9));
    expect(heard, <String>['waiting']);
    await tester.pump(const Duration(seconds: 2));
    expect(heard, <String>['waiting', 'done']);
    expect(note(tester), l10n.errNetwork);
    await answer(
      tester,
      const FoundAddress(label: 'Aminu Kano Crescent, Abuja', point: _wuse),
    );
    expect(point, _lekki.point);
  });

  // Asked for from home, it took its time, and an errand posted meanwhile
  // started at home.
  testWidgets('so is the phone\u2019s position, for as long as the phone has '
      'to find it', (tester) async {
    await pumpMap(tester, at: _wuse);
    Future<void> here() async {
      await tester.tap(find.byKey(locate));
      await tester.pump();
    }

    await here();
    expect(heard, <String>['waiting']);
    phone.readings.last.complete(LocationReading.fix(_lekki.point));
    await tester.pump();
    await tester.pump();
    expect(heard, <String>['waiting', 'pin', 'address', 'done']);

    heard.clear();
    await here();
    phone.readings.last.complete(
      const LocationReading.missing('location_denied'),
    );
    await tester.pump();
    expect(heard, <String>['waiting', 'done']);

    // The place searched for instead is what is waited for then.
    heard.clear();
    await here();
    await search(tester, '12 Admiralty Way');
    expect(heard, <String>['waiting']);
    await answer(tester, _lekki);
    expect(heard, <String>['waiting', 'pin', 'address', 'done']);

    // One that never comes is not waited for. Late, it still sets the pin.
    heard.clear();
    await here();
    await tester.pump(const Duration(seconds: 19));
    expect(heard, <String>['waiting']);
    await tester.pump(const Duration(seconds: 2));
    expect(heard, <String>['waiting', 'done']);
    heard.clear();
    phone.readings.last.complete(const LocationReading.fix(_wuse));
    await tester.pump();
    await tester.pump();
    expect(point, _wuse);
    expect(heard, <String>['pin', 'waiting', 'address', 'done']);
  });

  testWidgets('only the newest search moves the pin', (tester) async {
    await pumpMap(tester);
    await search(tester, 'Aminu Kano Crescent');
    await tester.enterText(find.byKey(box), '12 Admiralty Way');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(places.searches, hasLength(2));

    places.answers.first.complete(
      const FoundAddress(label: 'Aminu Kano Crescent, Abuja', point: _wuse),
    );
    await tester.pump();
    expect(point, isNull);
    await answer(tester, _lekki);
    expect(point, _lekki.point);
    expect(addresses, <String>[_lekki.label]);
  });

  testWidgets('of a search and the phone\u2019s position, the one asked for '
      'last sets the pin', (tester) async {
    await pumpMap(tester);
    // The position is slow; the person searches instead.
    await tester.tap(find.byKey(locate));
    await tester.pump();
    await search(tester, '12 Admiralty Way');
    await answer(tester, _lekki);
    phone.readings.single.complete(const LocationReading.fix(_wuse));
    await tester.pump();
    expect(point, _lekki.point);

    // And the other way round.
    await search(tester, '12 Admiralty Way');
    await tester.tap(find.byKey(locate));
    await tester.pump();
    places.answers.last.complete(_lekki);
    phone.readings.last.complete(const LocationReading.fix(_wuse));
    await tester.pump();
    await tester.pump();
    expect(point, _wuse);
    expect(note(tester), isNull);
    expect(addresses.last, 'near by');
  });

  group('on the map', () {
    final centre = defaultMapStart('NG').centre;

    testWidgets('opens on the country with no pin set, and a drag sets it', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester);
      await pumpMap(tester, maps: true);
      expect(map.openedAt, centre);
      expect(find.byKey(box), findsOneWidget);
      expect(find.byKey(locate), findsOneWidget);

      await map.rest(centre);
      expect(point, isNull);
      expect(find.text(l10n.mapPinNotSet), findsOneWidget);

      await map.dragTo(_wuse);
      expect(point, _wuse);
      await tester.pump();
      expect(find.text(l10n.mapFindingAddress), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(places.lookedUp, <GeoPoint>[_wuse]);
      expect(addresses, <String>['near by']);
      await tester.pump();
      expect(find.text(l10n.mapFindingAddress), findsNothing);
      expect(find.text(l10n.mapPickupHint), findsOneWidget);
    });

    testWidgets('a found address takes the map there and keeps its words', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester)
        ..passes = const GeoPoint(latitude: 7.5, longitude: 5.2);
      await pumpMap(tester, maps: true);
      await map.dragTo(_wuse);
      // The lookup for the spot before is still waiting.
      await search(tester, '12 Admiralty Way');
      await answer(tester, _lekki);
      expect(map.sentTo, <GeoPoint>[_lekki.point]);
      await map.rest(_lekki.point);
      await tester.pump(const Duration(seconds: 2));
      expect(point, _lekki.point);
      expect(addresses.last, _lekki.label);

      // To the right door, about 55 m on: still the address searched for.
      const door = GeoPoint(latitude: 6.4464, longitude: 3.4750);
      final before = addresses.length;
      await map.dragTo(door);
      await tester.pump(const Duration(seconds: 2));
      expect(point, door);
      expect(addresses, hasLength(before));
    });

    testWidgets('a point from outside takes the map there, even one it '
        'reported before', (tester) async {
      final map = FakeGoogleMap(tester);
      await pumpMap(tester, maps: true);
      await map.dragTo(_wuse);
      for (final given in <GeoPoint>[_lekki.point, _wuse]) {
        point = given;
        rebuild(tester);
        await tester.pump();
      }
      expect(map.sentTo, <GeoPoint>[_lekki.point, _wuse]);
      // It comes with its own address.
      await tester.pump(const Duration(seconds: 2));
      expect(places.lookedUp, isEmpty);
    });

    testWidgets('a pin placed by hand meanwhile is not taken away', (
      tester,
    ) async {
      final map = FakeGoogleMap(tester);
      await pumpMap(tester, maps: true);
      await search(tester, '12 Admiralty Way');
      await map.dragTo(_wuse);
      await answer(tester, _lekki);
      expect(point, _wuse);
      expect(map.sentTo, isEmpty);
      expect(find.byKey(go), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));

      // Nor when the phone finds out where it is.
      await tester.ensureVisible(find.byKey(locate));
      await tester.tap(find.byKey(locate));
      await tester.pump();
      const door = GeoPoint(latitude: 9.0800, longitude: 7.4700);
      await map.dragTo(door);
      phone.readings.single.complete(LocationReading.fix(_lekki.point));
      await tester.pump(const Duration(seconds: 2));
      expect(point, door);
      expect(map.sentTo, isEmpty);
      expect(heard.last, 'done');
    });

    // A page can lose the map and go on: a list it needs cannot be read again,
    // say. Told nothing, it could not send what it had for as long as it was
    // open.
    testWidgets('a page left without it does not wait for it', (tester) async {
      final map = FakeGoogleMap(tester);
      await pumpMap(tester, at: _lekki.point, maps: true);
      await map.dragTo(_wuse);
      expect(heard.last, 'waiting');
      heard.clear();
      shown = false;
      rebuild(tester);
      await tester.pump();
      // The pin is on a spot whose address nobody has looked up.
      expect(heard, <String>['no address', 'done']);

      shown = true;
      rebuild(tester);
      await tester.pump();
      heard.clear();
      await search(tester, '12 Admiralty Way');
      shown = false;
      rebuild(tester);
      await tester.pump();
      expect(heard, <String>['waiting', 'done']);
      await answer(tester, _lekki);
      expect(point, _wuse);
      expect(places.lookedUp, isEmpty);
    });
  });
}
