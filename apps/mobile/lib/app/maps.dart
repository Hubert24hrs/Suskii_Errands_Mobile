import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'device_location.dart';
import 'providers.dart';

/// Where the map opens when nothing better is known (no point, no saved
/// home, no position): the middle of the country, zoomed out far enough to
/// show it is not a place anybody chose. It is never reported as the pin
/// (see [pinCountsAsChosen]); it used to be Lagos Island at street zoom, and
/// a customer in Anambra who did not move the map posted an errand in Lagos.
({GeoPoint centre, double zoom}) defaultMapStart(String? countryCode) =>
    switch (countryCode?.toUpperCase()) {
      'RW' => (
        centre: const GeoPoint(latitude: -1.9403, longitude: 29.8739),
        zoom: 8,
      ),
      // Wave 1 (ADR-0048): the one served city in each, Côte d'Ivoire's
      // middle since it serves ten.
      'GH' => (
        centre: const GeoPoint(latitude: 5.6037, longitude: -0.1870),
        zoom: 10,
      ),
      'KE' => (
        centre: const GeoPoint(latitude: -1.2921, longitude: 36.8219),
        zoom: 10,
      ),
      'UG' => (
        centre: const GeoPoint(latitude: 0.3476, longitude: 32.5825),
        zoom: 10,
      ),
      'ZA' => (
        centre: const GeoPoint(latitude: -26.2041, longitude: 28.0473),
        zoom: 10,
      ),
      'CI' => (
        centre: const GeoPoint(latitude: 7.5400, longitude: -5.5471),
        zoom: 6,
      ),
      _ => (
        centre: const GeoPoint(latitude: 9.0820, longitude: 8.6753),
        zoom: 6,
      ),
    };

/// Whether the map coming to rest on [target] sets the pin. A map that
/// opened on the default centre ([chosen] false) and has not been touched
/// is still there, and that is not a pickup anybody picked: the camera
/// reports it when it first settles, and it must not count. A move of more
/// than [toleranceMetres] does, however it was made.
bool pinCountsAsChosen({
  required bool chosen,
  required GeoPoint startCentre,
  required GeoPoint target,
  double toleranceMetres = 50,
}) => chosen || metresBetween(startCentre, target) > toleranceMetres;

/// Pick a point by moving the map under a fixed pin, with the blurred
/// "providers near you" areas drawn on top (ADR-0022). The picked point is
/// reported when the map comes to rest.
///
/// Without a Google Maps key ([AppConfig.hasMaps] false: tests, and builds
/// whose CI has no key secret) the native SDK would refuse to start, so this
/// shows a location card instead: "use my location" still sets the point,
/// which is what matching needs.
class PickupMap extends ConsumerStatefulWidget {
  const PickupMap({
    required this.onChanged,
    super.key,
    this.point,
    this.areas = const <NearbyArea>[],
    this.height = 240,
    this.onAddress,
    this.startFromLastKnown = false,
    this.forVenue = false,
  }) : assert(
         !(forVenue && startFromLastKnown),
         "a venue never starts from the host's own position",
       );

  final GeoPoint? point;
  final ValueChanged<GeoPoint> onChanged;

  /// When set, the pin's position is turned into an address (the `geocode`
  /// function) and handed here, so the address field fills in: after "Use
  /// my location", and when the customer moves the map and it comes to rest
  /// (see [PinAddressLookup]). Not called when there is no address for the
  /// spot. The caller decides whether to use it (a typed address is never
  /// overwritten).
  final ValueChanged<String>? onAddress;
  final List<NearbyArea> areas;
  final double height;

  /// With no [point], start from the phone's last known position when
  /// location permission is already granted (never asks), and report it as
  /// the pin. Callers set it once they know there is no saved home address,
  /// which comes first.
  final bool startFromLastKnown;

  /// The pin is a meet-up's venue, which everybody can see. The words say
  /// venue, and there is no "Use my location": a host planning from home
  /// would publish their home with it.
  final bool forVenue;

  @override
  ConsumerState<PickupMap> createState() => _PickupMapState();
}

class _PickupMapState extends ConsumerState<PickupMap> {
  gm.GoogleMapController? _controller;
  GeoPoint? _target;
  bool _locating = false;
  String? _locationError;

  /// Whether the pin is somewhere somebody chose: a point given from
  /// outside, the phone's position, or the customer touching the map.
  /// Until then the map sits on the default centre and reports nothing.
  late bool _chosen = widget.point != null;

  /// Where the camera opened, to tell a real move from the first settle.
  GeoPoint? _startCentre;

  /// Whether the camera opened on a point given from outside, so settling
  /// there is that pin and not the default centre.
  bool _startIsPin = false;

  /// Whether the customer has touched the map.
  bool _touched = false;
  bool _triedLastKnown = false;

  late final PinAddressLookup _address = PinAddressLookup(
    lookUp: (GeoPoint point) => ref
        .read(placesRepositoryProvider)
        .reverseGeocode(
          point,
          language: Localizations.localeOf(context).languageCode,
        ),
    onAddress: (String label) {
      if (mounted) widget.onAddress?.call(label);
    },
  )..mark(widget.point);

  @override
  void initState() {
    super.initState();
    _maybeStartFromLastKnown();
  }

  /// Moves the pin to the phone's last known position, once, when nothing
  /// better is set and permission is already there. Never prompts.
  void _maybeStartFromLastKnown() {
    if (_triedLastKnown || !widget.startFromLastKnown) return;
    if (widget.point != null || _chosen) return;
    _triedLastKnown = true;
    unawaited(() async {
      final point = await ref.read(deviceLocationProvider).lastKnownIfGranted();
      if (!mounted || point == null || widget.point != null || _chosen) return;
      _chosen = true;
      _target = point;
      widget.onChanged(point);
      unawaited(
        _controller?.animateCamera(
          gm.CameraUpdate.newLatLngZoom(_latLng(point), 16),
        ),
      );
      if (widget.onAddress != null) await _address.now(point);
    }());
  }

  @override
  void dispose() {
    _address.dispose();
    _controller?.dispose();
    super.dispose();
  }

  /// The map came to rest with the pin on [target]: report the point, then
  /// look up the address there once the map has stayed put.
  void _onPinSettled(GeoPoint target) {
    final start = _startCentre;
    // Only a touch or the camera opening on a real pin makes a settle on the
    // opening spot count: a pin set from the phone's position before the
    // camera caught up must not be overwritten by the default centre.
    if (start != null &&
        !pinCountsAsChosen(
          chosen: _touched || _startIsPin,
          startCentre: start,
          target: target,
        )) {
      return;
    }
    _chosen = true;
    widget.onChanged(target);
    if (widget.onAddress != null) _address.settled(target);
  }

  @override
  void didUpdateWidget(PickupMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A point set from outside (the saved home address arriving after the
    // map was built) moves the camera; one the camera reported does not.
    final point = widget.point;
    final target = _target;
    if (point != null &&
        point != oldWidget.point &&
        (target == null ||
            (point.latitude - target.latitude).abs() > 1e-5 ||
            (point.longitude - target.longitude).abs() > 1e-5)) {
      _target = point;
      _chosen = true;
      // A point given from outside comes with its own address.
      _address.mark(point);
      unawaited(
        _controller?.animateCamera(
          gm.CameraUpdate.newLatLngZoom(_latLng(point), 16),
        ),
      );
    }
    _maybeStartFromLastKnown();
  }

  /// Asks for permission when it has not been asked, moves the pin to the
  /// phone's position at once, then fills in the address there. Each failure
  /// says why under the map: location off on the phone, permission refused,
  /// or no fix.
  Future<void> _useMyLocation() async {
    setState(() {
      _locating = true;
      _locationError = null;
    });
    final reading = await ref
        .read(deviceLocationProvider)
        .current(allowLastKnown: true);
    if (!mounted) return;
    setState(() => _locating = false);
    final point = reading.point;
    if (point == null) {
      setState(() => _locationError = reading.missingReason ?? 'unavailable');
      return;
    }
    _target = point;
    _chosen = true;
    widget.onChanged(point);
    unawaited(
      _controller?.animateCamera(
        gm.CameraUpdate.newLatLngZoom(_latLng(point), 16),
      ),
    );
    if (widget.onAddress != null) await _address.now(point);
  }

  /// Why the last "Use my location" failed, with the way out: a refused
  /// permission is fixed in the phone's settings, anything else by trying
  /// again. Shown under the map and on the no map card alike. It used to
  /// show only on the card, so on a real phone a failure looked like a
  /// button that did nothing.
  Widget? _locationProblem(AppLocalizations l10n, ThemeData theme) {
    final reason = _locationError;
    if (reason == null) return null;
    final denied = reason == 'location_denied';
    final off = reason == 'location_off';
    final location = ref.read(deviceLocationProvider);
    return Row(
      key: const ValueKey<String>('map.locationError'),
      children: <Widget>[
        Expanded(
          child: Text(
            denied
                ? l10n.addressDenied
                : off
                ? l10n.mapLocationOff
                : l10n.errLocationUnavailable,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
        if (denied)
          TextButton(
            onPressed: () => unawaited(location.openSettings()),
            child: Text(l10n.addressOpenSettings),
          ),
        if (off)
          TextButton(
            onPressed: () => unawaited(location.openLocationSettings()),
            child: Text(l10n.mapTurnOnLocation),
          ),
      ],
    );
  }

  static gm.LatLng _latLng(GeoPoint p) => gm.LatLng(p.latitude, p.longitude);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final config = ref.watch(appConfigProvider);
    final point = widget.point;
    final forVenue = widget.forVenue;

    final locateButton = OutlinedButton.icon(
      key: const ValueKey<String>('map.useMyLocation'),
      onPressed: _locating ? null : _useMyLocation,
      icon: _locating
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.my_location_rounded),
      label: Text(l10n.mapUseMyLocation),
    );

    if (!config.hasMaps) {
      return SGlass(
        key: const ValueKey<String>('map.fallback'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  point == null ? Icons.location_searching : Icons.place,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: SSpacing.sm),
                Expanded(
                  child: Text(
                    point == null
                        ? (forVenue
                              ? l10n.meetFormMapNeeded
                              : l10n.mapPickupNeeded)
                        : (forVenue ? l10n.meetFormMapSet : l10n.mapPickupSet),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: SSpacing.xs),
            Text(
              forVenue ? l10n.meetFormMapUnavailable : l10n.mapUnavailable,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (!forVenue) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              locateButton,
            ],
            if (_locationError != null) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              ?_locationProblem(l10n, theme),
            ],
          ],
        ),
      );
    }

    final primary = theme.colorScheme.primary;
    final start = defaultMapStart(
      ref.watch(bootstrapProvider).value?.countryPack.countryCode,
    );
    // Fixed when the map is first built: the camera opened there.
    if (_startCentre == null) _startIsPin = point != null;
    final startCentre = _startCentre ??= point ?? start.centre;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: SRadius.borderLg,
          child: SizedBox(
            height: widget.height,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                // Any touch on the map is the customer placing the pin.
                Listener(
                  onPointerDown: (_) => _chosen = _touched = true,
                  child: gm.GoogleMap(
                    key: const ValueKey<String>('map.google'),
                    initialCameraPosition: gm.CameraPosition(
                      target: _latLng(startCentre),
                      zoom: point == null ? start.zoom : 16,
                    ),
                    onMapCreated: (c) {
                      _controller = c;
                      // A pin that arrived before the map did (the phone's
                      // position, the saved home): show it.
                      final p = widget.point;
                      if (p != null && !_startIsPin) {
                        unawaited(
                          c.moveCamera(
                            gm.CameraUpdate.newLatLngZoom(_latLng(p), 16),
                          ),
                        );
                      }
                    },
                    onCameraMove: (pos) => _target = GeoPoint(
                      latitude: pos.target.latitude,
                      longitude: pos.target.longitude,
                    ),
                    onCameraIdle: () {
                      final target = _target;
                      if (target != null) _onPinSettled(target);
                    },
                    myLocationButtonEnabled: false,
                    zoomControlsEnabled: false,
                    mapToolbarEnabled: false,
                    circles: <gm.Circle>{
                      for (final (int i, NearbyArea a) in widget.areas.indexed)
                        gm.Circle(
                          circleId: gm.CircleId('area-$i'),
                          center: _latLng(a.center),
                          // About a grid cell across: an area, never a spot.
                          radius: 600,
                          strokeWidth: 0,
                          fillColor: primary.withValues(alpha: 0.18),
                        ),
                    },
                    // Inside a scrolling form the map takes the drag, or the
                    // page would scroll instead of the map panning.
                    gestureRecognizers:
                        const <Factory<OneSequenceGestureRecognizer>>{
                          Factory<OneSequenceGestureRecognizer>(
                            EagerGestureRecognizer.new,
                          ),
                        },
                  ),
                ),
                // The pin stays in the middle; the map moves under it.
                IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 36),
                    child: Icon(Icons.location_on, size: 44, color: primary),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: SSpacing.sm),
        Text(
          point == null
              ? (forVenue ? l10n.meetFormMapNotSet : l10n.mapPinNotSet)
              : (forVenue ? l10n.meetFormMapHint : l10n.mapPickupHint),
          key: const ValueKey<String>('map.hint'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: point == null
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (!forVenue) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: locateButton,
          ),
        ],
        if (_locationError != null) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          ?_locationProblem(l10n, theme),
        ],
      ],
    );
  }
}

/// Metres between two points. Equirectangular: exact enough for the tens of
/// metres a pin is compared over.
double metresBetween(GeoPoint a, GeoPoint b) {
  const earth = 6371000.0;
  const rad = math.pi / 180;
  final x =
      (b.longitude - a.longitude) *
      rad *
      math.cos((a.latitude + b.latitude) / 2 * rad);
  final y = (b.latitude - a.latitude) * rad;
  return earth * math.sqrt(x * x + y * y);
}

/// Turns where the map pin comes to rest into an address, for the field
/// beside the map. A lookup waits until the pin has stayed put for
/// [debounce], so dragging the map makes one call and not one per frame, and
/// is skipped when the pin is within [minMoveMetres] of the last address,
/// so the camera settling where it already was costs nothing. Each lookup
/// spends the customer's hourly geocode allowance (`geocode.hourly_per_user`).
/// An answer that arrives after a later move is dropped.
class PinAddressLookup {
  PinAddressLookup({
    required this.lookUp,
    required this.onAddress,
    this.debounce = const Duration(milliseconds: 1200),
    this.minMoveMetres = 25,
  });

  final Future<String?> Function(GeoPoint point) lookUp;
  final ValueChanged<String> onAddress;
  final Duration debounce;
  final double minMoveMetres;

  GeoPoint? _addressedAt;
  Timer? _timer;
  int _request = 0;

  /// [point] already has its address (set from outside, such as the saved
  /// home address): settling there looks nothing up.
  void mark(GeoPoint? point) => _addressedAt = point;

  /// The pin came to rest on [point].
  void settled(GeoPoint point) {
    final last = _addressedAt;
    if (last != null && metresBetween(last, point) < minMoveMetres) return;
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(now(point)));
  }

  /// Looks up [point] straight away ("Use my location").
  Future<void> now(GeoPoint point) async {
    _timer?.cancel();
    final request = ++_request;
    _addressedAt = point;
    String? label;
    try {
      label = await lookUp(point);
    } on Object {
      // No geocoder, the allowance spent or no network: the customer types.
      label = null;
    }
    if (request != _request) return;
    if (label != null && label.isNotEmpty) onAddress(label);
  }

  void dispose() {
    _timer?.cancel();
    _request++;
  }
}
