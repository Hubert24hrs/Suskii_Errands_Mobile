import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'providers.dart';

/// The three places of an errand on a map: where it starts, where it goes and
/// where the provider was last seen.
///
/// Whoever moves the map keeps their view until the provider leaves it.
/// Without a Google Maps key ([AppConfig.hasMaps] false: tests, and builds
/// whose CI has no key secret) the places are drawn as dots on a plain card.
class TripMap extends ConsumerStatefulWidget {
  const TripMap({super.key, this.pickup, this.destination, this.provider});

  final GeoPoint? pickup;
  final GeoPoint? destination;
  final GeoPoint? provider;

  /// Google draws a light map in both themes, so the pins and the key under
  /// the map have one color each.
  static const Color pickupColor = Color(0xFF127A48);
  static const Color destinationColor = Color(0xFFC41A0A);
  static const Color providerColor = Color(0xFF1A73E8);

  @override
  ConsumerState<TripMap> createState() => _TripMapState();
}

class _TripMapState extends ConsumerState<TripMap> {
  gm.GoogleMapController? _controller;

  List<GeoPoint> get _places => <GeoPoint>[
    ?widget.pickup,
    ?widget.destination,
    ?widget.provider,
  ];

  static gm.LatLng _latLng(GeoPoint p) => gm.LatLng(p.latitude, p.longitude);

  @override
  void didUpdateWidget(TripMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final provider = widget.provider;
    if (provider == null || provider == oldWidget.provider) return;
    if (oldWidget.provider == null) {
      unawaited(_showAll());
    } else {
      unawaited(_keepInView(provider));
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _showAll() async {
    final bounds = tripBounds(_places);
    final controller = _controller;
    if (bounds == null || controller == null) return;
    await controller.moveCamera(
      gm.CameraUpdate.newLatLngBounds(
        gm.LatLngBounds(
          southwest: _latLng(bounds.southWest),
          northeast: _latLng(bounds.northEast),
        ),
        56,
      ),
    );
  }

  Future<void> _keepInView(GeoPoint provider) async {
    final controller = _controller;
    if (controller == null) return;
    final view = await controller.getVisibleRegion();
    if (!mounted || view.contains(_latLng(provider))) return;
    await controller.animateCamera(
      gm.CameraUpdate.newLatLng(_latLng(provider)),
    );
  }

  gm.Marker _marker(String id, GeoPoint point, double hue, String title) =>
      gm.Marker(
        markerId: gm.MarkerId(id),
        position: _latLng(point),
        icon: gm.BitmapDescriptor.defaultMarkerWithHue(hue),
        infoWindow: gm.InfoWindow(title: title),
        zIndexInt: id == 'provider' ? 2 : 1,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final places = _places;
    final pickup = widget.pickup;
    final destination = widget.destination;
    final provider = widget.provider;
    final hasMaps = ref.watch(appConfigProvider).hasMaps;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          child: Semantics(
            label: l10n.trackingMapLabel,
            child: ClipRRect(
              borderRadius: SRadius.borderLg,
              child: hasMaps && places.isNotEmpty
                  ? gm.GoogleMap(
                      key: const ValueKey<String>('trip.google'),
                      initialCameraPosition: gm.CameraPosition(
                        target: _latLng(provider ?? places.first),
                        zoom: 15,
                      ),
                      onMapCreated: (controller) {
                        _controller = controller;
                        if (_places.length > 1) unawaited(_showAll());
                      },
                      markers: <gm.Marker>{
                        if (pickup != null)
                          _marker(
                            'pickup',
                            pickup,
                            gm.BitmapDescriptor.hueGreen,
                            l10n.trackingLegendPickup,
                          ),
                        if (destination != null)
                          _marker(
                            'destination',
                            destination,
                            gm.BitmapDescriptor.hueRed,
                            l10n.trackingLegendDestination,
                          ),
                        if (provider != null)
                          _marker(
                            'provider',
                            provider,
                            gm.BitmapDescriptor.hueAzure,
                            l10n.trackingLegendProvider,
                          ),
                      },
                      myLocationButtonEnabled: false,
                      mapToolbarEnabled: false,
                    )
                  : ColoredBox(
                      color: Theme.of(context).colorScheme.surfaceContainer,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _DotsPainter(
                          pickup: pickup,
                          destination: destination,
                          provider: provider,
                        ),
                      ),
                    ),
            ),
          ),
        ),
        const SizedBox(height: SSpacing.sm),
        Wrap(
          spacing: SSpacing.lg,
          runSpacing: SSpacing.xs,
          children: <Widget>[
            if (pickup != null)
              _LegendDot(TripMap.pickupColor, l10n.trackingLegendPickup),
            if (destination != null)
              _LegendDot(
                TripMap.destinationColor,
                l10n.trackingLegendDestination,
              ),
            if (provider != null)
              _LegendDot(TripMap.providerColor, l10n.trackingLegendProvider),
          ],
        ),
      ],
    );
  }
}

/// The smallest box that holds every one of [places], or null with none. Two
/// places in one spot get a box a street wide, so the camera does not go to
/// the deepest zoom.
({GeoPoint southWest, GeoPoint northEast})? tripBounds(List<GeoPoint> places) {
  if (places.isEmpty) return null;
  final lats = places.map((p) => p.latitude);
  final lngs = places.map((p) => p.longitude);
  var south = lats.reduce(math.min);
  var north = lats.reduce(math.max);
  var west = lngs.reduce(math.min);
  var east = lngs.reduce(math.max);
  const street = 0.002;
  if (north - south < street) {
    final middle = (north + south) / 2;
    south = middle - street / 2;
    north = middle + street / 2;
  }
  if (east - west < street) {
    final middle = (east + west) / 2;
    west = middle - street / 2;
    east = middle + street / 2;
  }
  return (
    southWest: GeoPoint(latitude: south, longitude: west),
    northEast: GeoPoint(latitude: north, longitude: east),
  );
}

class _LegendDot extends StatelessWidget {
  const _LegendDot(this.color, this.label);

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: SSpacing.xs),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.bodySmall),
      ),
    ],
  );
}

class _DotsPainter extends CustomPainter {
  _DotsPainter({this.pickup, this.destination, this.provider});

  final GeoPoint? pickup;
  final GeoPoint? destination;
  final GeoPoint? provider;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = tripBounds(<GeoPoint>[?pickup, ?destination, ?provider]);
    if (bounds == null) return;
    const pad = 28.0;
    final (:southWest, :northEast) = bounds;
    Offset at(GeoPoint p) => Offset(
      pad +
          (p.longitude - southWest.longitude) /
              (northEast.longitude - southWest.longitude) *
              (size.width - 2 * pad),
      size.height -
          pad -
          (p.latitude - southWest.latitude) /
              (northEast.latitude - southWest.latitude) *
              (size.height - 2 * pad),
    );
    void dot(GeoPoint? p, Color color, double radius) {
      if (p != null) canvas.drawCircle(at(p), radius, Paint()..color = color);
    }

    dot(pickup, TripMap.pickupColor, 7);
    dot(destination, TripMap.destinationColor, 7);
    dot(provider, TripMap.providerColor.withValues(alpha: 0.3), 13);
    dot(provider, TripMap.providerColor, 7);
  }

  @override
  bool shouldRepaint(_DotsPainter old) =>
      old.pickup != pickup ||
      old.destination != destination ||
      old.provider != provider;
}
