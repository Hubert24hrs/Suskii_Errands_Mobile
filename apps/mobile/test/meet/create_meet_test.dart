import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/maps.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Hosting a meet-up (finding M1): the venue is the pin on the map. The
/// host's own position is never read, so somebody planning from home cannot
/// publish their home as the venue.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const park = GeoPoint(latitude: 6.4338, longitude: 3.4290);

  Finder byKey(String key) => find.byKey(ValueKey<String>(key));
  // The form's own, not the description field's.
  final list = find
      .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
      .first;

  /// The form, filled in except for the pin.
  Future<TestApp> filledForm(
    WidgetTester tester, {
    required _HostAtHome location,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        deviceLocationProvider.overrideWithValue(location),
        ...overrides,
      ],
    );
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.meetNew);
    await settle(tester);
    location.asked = 0;
    await tester.enterText(
      find.descendant(
        of: byKey('meet.title'),
        matching: find.byType(TextField),
      ),
      'Sunday picnic',
    );
    await tester.enterText(
      find.descendant(
        of: byKey('meet.venue'),
        matching: find.byType(TextField),
      ),
      'Muri Okunola Park',
    );
    await settle(tester);
    return app;
  }

  /// Moves the form itself: a drag that starts on the map moves the map. The
  /// end is where the list thinks it is until what is there has been built.
  Future<void> scroll(WidgetTester tester, {required bool toEnd}) async {
    final position = tester.state<ScrollableState>(list).position;
    double target() => toEnd ? position.maxScrollExtent : 0;
    do {
      position.jumpTo(target());
      await settle(tester);
    } while (position.pixels != target());
  }

  /// The map comes to rest with the pin on [point]. Without a Maps key the
  /// map is a card, so the page's side of it is called directly.
  Future<void> pin(WidgetTester tester, GeoPoint point) async {
    await scroll(tester, toEnd: false);
    tester.widget<PickupMap>(find.byType(PickupMap)).onChanged(point);
    await settle(tester);
  }

  Future<void> publish(WidgetTester tester) async {
    await scroll(tester, toEnd: true);
    await tester.tap(byKey('meet.publish'));
    await settle(tester);
  }

  testWidgets('the venue is the pin, and where the host is is never asked', (
    tester,
  ) async {
    final location = _HostAtHome();
    final app = await filledForm(tester, location: location);
    final before = app.database.meetups.length;

    // Everybody will see the place, and the form says so.
    expect(find.text(l10n.meetFormVenuePublic), findsOneWidget);
    expect(byKey('map.useMyLocation'), findsNothing);
    await publish(tester);
    expect(find.text(l10n.meetFormVenueNeeded), findsOneWidget);
    expect(app.database.meetups.length, before);

    await pin(tester, park);
    expect(find.text(l10n.meetFormMapSet), findsOneWidget);
    await publish(tester);

    final hosted = app.database.meetups.values.singleWhere(
      (Meetup m) => m.title == 'Sunday picnic',
    );
    expect(hosted.venue, park);
    expect(location.asked, 0);
    await app.dispose(tester);
  });

  testWidgets('on the map itself the words say venue, and moving it pins', (
    tester,
  ) async {
    final app = await filledForm(
      tester,
      location: _HostAtHome(),
      overrides: <Override>[appConfigProvider.overrideWithValue(_withMaps)],
    );
    final map = tester.widget<gm.GoogleMap>(byKey('map.google'));
    // The camera settling where it opened is not a venue anybody chose.
    map.onCameraMove!(map.initialCameraPosition);
    map.onCameraIdle!();
    await settle(tester);
    expect(find.text(l10n.meetFormMapNotSet), findsOneWidget);
    expect(byKey('map.useMyLocation'), findsNothing);

    map.onCameraMove!(
      gm.CameraPosition(target: gm.LatLng(park.latitude, park.longitude)),
    );
    map.onCameraIdle!();
    await settle(tester);
    expect(find.text(l10n.meetFormMapHint), findsOneWidget);
    await publish(tester);
    final hosted = app.database.meetups.values.singleWhere(
      (Meetup m) => m.title == 'Sunday picnic',
    );
    expect(hosted.venue, park);
    await app.dispose(tester);
  });

  testWidgets('a retry is the same meet-up until the pin really moves', (
    tester,
  ) async {
    final keys = <String>[];
    final app = await filledForm(
      tester,
      location: _HostAtHome(),
      overrides: <Override>[
        meetupRepositoryProvider.overrideWith(
          (Ref ref) => _LostAnswers(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            keys,
          ),
        ),
      ],
    );
    await pin(tester, park);
    await publish(tester);
    // The map scrolled away and back: the same pin, give or take rounding.
    await pin(
      tester,
      GeoPoint(latitude: park.latitude + 0.000001, longitude: park.longitude),
    );
    await publish(tester);
    // A few hundred metres is another venue.
    await pin(
      tester,
      GeoPoint(latitude: park.latitude + 0.003, longitude: park.longitude),
    );
    await publish(tester);

    final [first, retry, moved] = keys;
    expect(retry, first);
    expect(moved, isNot(first));
    await app.dispose(tester);
  });

  testWidgets('the words fit what the server takes, and the places too', (
    tester,
  ) async {
    final app = await filledForm(tester, location: _HostAtHome());
    Finder box(String key) =>
        find.descendant(of: byKey(key), matching: find.byType(TextField));
    String typed(String key) =>
        tester.widget<TextField>(box(key)).controller!.text;
    for (final (key, most) in <(String, int)>[
      ('meet.title', 80),
      ('meet.description', 1000),
      ('meet.venue', 120),
    ]) {
      await tester.enterText(box(key), 'a' * (most + 5));
      await settle(tester);
      expect(typed(key), hasLength(most), reason: key);
    }
    await pin(tester, park);
    await scroll(tester, toEnd: true);

    // Nothing goes until the places are right, and the field says so.
    for (final (places, fits) in <(String, bool)>[
      ('', false),
      ('1', false),
      ('501', false),
      ('2', true),
      ('500', true),
    ]) {
      await tester.enterText(box('meet.capacity'), places);
      await settle(tester);
      expect(
        find.text(l10n.meetFormCapacityNeeded),
        fits ? findsNothing : findsOneWidget,
        reason: 'places "$places"',
      );
      expect(
        tester.widget<SButton>(byKey('meet.publish')).onPressed,
        fits ? isNotNull : isNull,
        reason: 'places "$places"',
      );
    }
    await publish(tester);
    final hosted = app.database.meetups.values.singleWhere(
      (Meetup m) => m.capacity == 500,
    );
    expect(hosted.title, hasLength(80));
    expect(hosted.venueName, hasLength(120));
    expect(hosted.description, hasLength(1000));
    await app.dispose(tester);
  });
}

/// A build with a Maps key, as the store's are.
const AppConfig _withMaps = AppConfig(
  flavor: AppFlavor.dev,
  supabaseUrl: '',
  supabaseAnonKey: '',
  aiServiceBaseUrl: '',
  sentryDsn: '',
  privacyPolicyUrl: '',
  termsUrl: '',
  supportEmail: '',
  googleWebClientId: '',
  googleIosClientId: '',
  googleMapsApiKey: 'test',
  firebaseApiKey: '',
  firebaseAppId: '',
  firebaseMessagingSenderId: '',
  firebaseProjectId: '',
  revenueCatAndroidKey: '',
  revenueCatIosKey: '',
);

/// The host is at home. Any reading of it counts.
class _HostAtHome implements DeviceLocation {
  static const GeoPoint home = GeoPoint(latitude: 6.6018, longitude: 3.3515);
  int asked = 0;

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationAccess> ensureAccess() async {
    asked++;
    return LocationAccess.granted;
  }

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async {
    asked++;
    return const LocationReading.fix(home);
  }

  @override
  Future<GeoPoint?> lastKnownIfGranted() async {
    asked++;
    return home;
  }

  @override
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  }) async => null;

  @override
  Future<bool> openSettings() async => true;

  @override
  Future<bool> openLocationSettings() async => true;

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) =>
      const Stream<LiveFix>.empty();
}

/// Publishing reaches the server every time and the answer is lost.
class _LostAnswers extends MockMeetupRepository {
  _LostAnswers(super.db, super.behavior, this.keys);

  final List<String> keys;

  @override
  Future<String> createMeetup(
    MeetupDraft draft, {
    required String idempotencyKey,
  }) async {
    keys.add(idempotencyKey);
    throw const AppError(ErrorCodes.network);
  }
}
