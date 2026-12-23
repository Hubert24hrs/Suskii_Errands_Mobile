import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:google_maps_flutter_platform_interface/google_maps_flutter_platform_interface.dart'
    show
        GoogleMapsFlutterPlatform,
        GroundOverlayUpdates,
        MethodChannelGoogleMapsFlutter;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/trip_map.dart';
import 'package:suskii_mobile/features/customer/tracking_page.dart';

class _Tracking implements TrackingRepository {
  final StreamController<LivePosition> positions =
      StreamController<LivePosition>.broadcast();

  @override
  Stream<LivePosition> watchProviderLocation(String jobId) => positions.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const GeoPoint _yaba = GeoPoint(latitude: 6.5158, longitude: 3.3711);
const GeoPoint _ikeja = GeoPoint(latitude: 6.6018, longitude: 3.3515);
const GeoPoint _onTheRoad = GeoPoint(latitude: 6.5571, longitude: 3.3619);

JobRequest _errand(JobStatus status) => JobRequest(
  id: 'job-1',
  customerId: 'me',
  categoryId: 'errands',
  isCustomCategory: false,
  description: 'Bring my parcel.',
  mediaPaths: const <String>[],
  pickup: const PlaceRef(label: 'Yaba', point: _yaba),
  destination: const PlaceRef(label: 'Ikeja', point: _ikeja),
  urgency: Urgency.standard,
  status: status,
  createdAt: DateTime.utc(2026, 12, 22, 9),
);

void main() {
  late _Tracking tracking;
  late StreamController<JobRequest> job;

  setUp(() {
    tracking = _Tracking();
    job = StreamController<JobRequest>();
  });

  Future<AppLocalizations> pump(
    WidgetTester tester, {
    JobStatus status = JobStatus.enRoute,
    AppConfig? config,
  }) async {
    job.add(_errand(status));
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          requestDetailProvider.overrideWith((ref, id) => job.stream),
          trackingRepositoryProvider.overrideWithValue(tracking),
          bootstrapProvider.overrideWith(
            (ref) => throw const AppError(ErrorCodes.network),
          ),
          if (config != null) appConfigProvider.overrideWithValue(config),
        ],
        child: MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const TrackingPage(jobId: 'job-1'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return AppLocalizations.of(tester.element(find.byType(TrackingPage)));
  }

  /// The provider was at [point], [ago] before now.
  Future<void> seen(
    WidgetTester tester,
    GeoPoint point, [
    Duration ago = Duration.zero,
  ]) async {
    tracking.positions.add(
      LivePosition(point: point, at: clock.now().subtract(ago)),
    );
    await tester.pump();
    await tester.pump();
  }

  Finder says(String text) => find.textContaining(text);

  TripMap map(WidgetTester tester) =>
      tester.widget<TripMap>(find.byType(TripMap));

  testWidgets('on the way, the page says it waits, then how old the last '
      'position is, and the age grows by itself', (tester) async {
    final l10n = await pump(tester);
    expect(find.text(l10n.trackingWaiting), findsOneWidget);
    expect(find.text(l10n.trackingLegendPickup), findsOneWidget);
    expect(find.text(l10n.trackingLegendDestination), findsOneWidget);
    expect(find.text(l10n.trackingLegendProvider), findsNothing);

    await seen(tester, _onTheRoad);
    expect(find.text(l10n.trackingLegendProvider), findsOneWidget);
    expect(map(tester).provider, _onTheRoad);
    expect(find.text('Position updated just now.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 75));
    expect(find.text('Position updated 1 minute ago.'), findsOneWidget);
    await tester.pump(const Duration(minutes: 5));
    expect(says('Position updated 6 minutes ago.'), findsOneWidget);
    expect(says(l10n.trackingOld), findsOneWidget);

    await seen(tester, _ikeja);
    expect(find.text('Position updated just now.'), findsOneWidget);
    expect(map(tester).provider, _ikeja);
  });

  testWidgets('the last place they were seen is on the map with its real age', (
    tester,
  ) async {
    final l10n = await pump(tester);
    await seen(tester, _onTheRoad, const Duration(minutes: 7));
    expect(map(tester).provider, _onTheRoad);
    expect(
      find.text('Position updated 7 minutes ago. ${l10n.trackingOld}'),
      findsOneWidget,
    );
  });

  testWidgets('before they set off and after the work, no position is shown', (
    tester,
  ) async {
    final l10n = await pump(tester, status: JobStatus.assigned);
    expect(find.text(l10n.trackingNotYet), findsOneWidget);
    expect(map(tester).provider, isNull);

    job.add(_errand(JobStatus.arrived));
    await tester.pump();
    await tester.pump();
    await seen(tester, _ikeja);
    expect(map(tester).provider, _ikeja);

    job.add(_errand(JobStatus.completedByProvider));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.trackingDone), findsOneWidget);
    expect(map(tester).provider, isNull);

    // A dispute may stop the work halfway, so it does not say it was done.
    job.add(_errand(JobStatus.disputed));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.trackingDone), findsNothing);
    expect(find.text(l10n.trackingStopped), findsOneWidget);
    expect(map(tester).provider, isNull);
  });

  testWidgets('the street map shows everybody, then follows only a provider '
      'who leaves the view', (tester) async {
    final google = _Google(tester);
    await pump(tester, config: _withMaps);
    expect(google.places, <String, GeoPoint>{
      'pickup': _yaba,
      'destination': _ikeja,
    });
    expect(google.moves, <String>['newLatLngBounds']);

    await seen(tester, _onTheRoad);
    expect(google.places['provider'], _onTheRoad);
    expect(google.moves, <String>['newLatLngBounds', 'newLatLngBounds']);

    // Still in view: whoever moved the map keeps what they look at.
    await seen(tester, const GeoPoint(latitude: 6.56, longitude: 3.36));
    expect(google.moves, hasLength(2));

    await seen(tester, const GeoPoint(latitude: 6.9, longitude: 3.36));
    expect(google.moves, <String>[
      'newLatLngBounds',
      'newLatLngBounds',
      'newLatLng',
    ]);
  });

  group('the box around the places', () {
    test('holds every one of them', () {
      final box = tripBounds(<GeoPoint>[_yaba, _ikeja, _onTheRoad])!;
      expect(
        box.southWest,
        const GeoPoint(latitude: 6.5158, longitude: 3.3515),
      );
      expect(
        box.northEast,
        const GeoPoint(latitude: 6.6018, longitude: 3.3711),
      );
    });

    test('is a street wide when they are in one spot', () {
      final box = tripBounds(<GeoPoint>[_yaba, _yaba])!;
      expect(
        box.northEast.latitude - box.southWest.latitude,
        closeTo(0.002, 1e-9),
      );
      expect(
        box.northEast.longitude - box.southWest.longitude,
        closeTo(0.002, 1e-9),
      );
    });

    test('is nothing with no place', () => expect(tripBounds([]), isNull));
  });
}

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

class _Plugin extends MethodChannelGoogleMapsFlutter {
  @override
  Future<void> updateGroundOverlays(
    GroundOverlayUpdates groundOverlayUpdates, {
    required int mapId,
  }) async {}
}

/// Answers for the native map, which a widget test has none of. Its view is
/// always Lagos from Yaba to Ikeja; [moves] are the camera moves asked for.
class _Google {
  _Google(this.tester) {
    final plugin = GoogleMapsFlutterPlatform.instance;
    GoogleMapsFlutterPlatform.instance = _Plugin();
    addTearDown(() => GoogleMapsFlutterPlatform.instance = plugin);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      MethodCall call,
    ) async {
      final args = call.arguments;
      switch (call.method) {
        case 'create':
          final channel = MethodChannel(
            'plugins.flutter.io/google_maps_${(args as Map)['id']}',
          );
          messenger.setMockMethodCallHandler(channel, _onMapCall);
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          return 0;
        case 'resize':
          return <String, Object?>{
            'width': (args as Map)['width'],
            'height': args['height'],
          };
        default:
          return null;
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
  }

  final WidgetTester tester;
  final List<String> moves = <String>[];

  Map<String, GeoPoint> get places => <String, GeoPoint>{
    for (final m
        in tester.widget<gm.GoogleMap>(find.byType(gm.GoogleMap)).markers)
      m.markerId.value: GeoPoint(
        latitude: m.position.latitude,
        longitude: m.position.longitude,
      ),
  };

  Future<Object?> _onMapCall(MethodCall call) async {
    switch (call.method) {
      case 'camera#animate' || 'camera#move':
        final update = (call.arguments as Map)['cameraUpdate'] as List<Object?>;
        moves.add(update.first! as String);
        return null;
      case 'map#getVisibleRegion':
        return <String, Object?>{
          'southwest': <double>[6.45, 3.3],
          'northeast': <double>[6.65, 3.42],
        };
      default:
        return null;
    }
  }
}
