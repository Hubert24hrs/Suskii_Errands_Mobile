import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:google_maps_flutter_platform_interface/google_maps_flutter_platform_interface.dart'
    show
        GoogleMapsFlutterPlatform,
        GroundOverlayUpdates,
        MethodChannelGoogleMapsFlutter;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

/// The mock build's configuration with a Google Maps key, so screens draw the
/// map instead of the location card. Install a [FakeGoogleMap] with it.
const AppConfig mapsConfig = AppConfig(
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

/// The plugin's own stand-in where no platform has registered one, with the
/// one call it leaves out and a map makes each time its page is built again.
class _Plugin extends MethodChannelGoogleMapsFlutter {
  @override
  Future<void> updateGroundOverlays(
    GroundOverlayUpdates groundOverlayUpdates, {
    required int mapId,
  }) async {}
}

/// Answers for the native map view, which a widget test has none of: the
/// view is created and draws nothing. [sentTo] is where the app has moved the
/// camera; [rest] is the map coming to rest somewhere, and [dragTo] the
/// person moving it there.
class FakeGoogleMap {
  FakeGoogleMap(this.tester) {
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
  final List<GeoPoint> sentTo = <GeoPoint>[];

  /// Where the camera is seen first once the app has sent it somewhere: a
  /// phone's map can say so before the app has drawn its next frame. Null
  /// says nothing until [rest].
  GeoPoint? passes;

  Future<Object?> _onMapCall(MethodCall call) async {
    if (call.method == 'camera#animate' || call.method == 'camera#move') {
      final update = (call.arguments as Map)['cameraUpdate'] as List<Object?>;
      if (update.first == 'newLatLngZoom') {
        final [lat as double, lng as double] = update[1]! as List<Object?>;
        sentTo.add(GeoPoint(latitude: lat, longitude: lng));
      }
      final seen = passes;
      if (seen != null) _move(seen);
    }
    return null;
  }

  Finder get finder => find.byType(gm.GoogleMap);

  gm.GoogleMap get _map => tester.widget<gm.GoogleMap>(finder);

  /// Where the map opened.
  GeoPoint get openedAt {
    final target = _map.initialCameraPosition.target;
    return GeoPoint(latitude: target.latitude, longitude: target.longitude);
  }

  void _move(GeoPoint point) => _map.onCameraMove!(
    gm.CameraPosition(target: gm.LatLng(point.latitude, point.longitude)),
  );

  /// The map comes to rest with the pin on [point], and with [onTo] is moved
  /// on there before the next frame.
  Future<void> rest(GeoPoint point, {GeoPoint? onTo}) async {
    _move(point);
    _map.onCameraIdle!();
    if (onTo != null) _move(onTo);
    await tester.pump();
  }

  /// The person moves the map until the pin is on [point], and with [onTo]
  /// goes straight on.
  Future<void> dragTo(GeoPoint point, {GeoPoint? onTo}) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    final gesture = await tester.startGesture(tester.getCenter(finder));
    await gesture.up();
    await rest(point, onTo: onTo);
  }
}
