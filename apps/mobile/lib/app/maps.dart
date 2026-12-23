import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'device_country.dart';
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
///
/// With [showSearch] a box above it finds a typed address and puts the pin
/// there, so a pin needs no location permission and no maps key.
class PickupMap extends ConsumerStatefulWidget {
  const PickupMap({
    required this.onChanged,
    super.key,
    this.point,
    this.areas = const <NearbyArea>[],
    this.height = 240,
    this.showSearch = false,
    this.countryCode,
    this.onFound,
    this.onWaiting,
    this.onNoAddress,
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

  /// Whether to show the address search. It asks only when the customer
  /// presses search: half an address can match another place, and every ask
  /// spends their hourly allowance.
  final bool showSearch;

  /// Where the search looks; the country the app is showing when null.
  final String? countryCode;

  /// The address a search found, after [onChanged] has had its point. Null
  /// hands it to [onAddress] like any other. A page whose address field the
  /// customer may have typed in needs its own: they asked for this address,
  /// so what the field says is about the last pin.
  final ValueChanged<String>? onFound;

  /// Whether the address of the pin, a place searched for or the phone's
  /// position is still on its way, for a page that sends the pin and its
  /// address together: until then what it was given is about the spot before.
  /// An address or a search takes ten seconds at most, a position twenty.
  final ValueChanged<bool>? onWaiting;

  /// The pin was set but no address was found there, for a page that asks
  /// the customer to type it: whether the pin has left the spot of the last
  /// address too. Only when [onAddress] is set too.
  final ValueChanged<bool>? onNoAddress;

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

class _PickupMapState extends ConsumerState<PickupMap>
    with AutomaticKeepAliveClientMixin<PickupMap> {
  gm.GoogleMapController? _controller;
  GeoPoint? _target;

  /// The point the page was handed last. It comes back as
  /// [PickupMap.point], and is not one from outside, wherever a moving
  /// camera has got to by then.
  GeoPoint? _reported;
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

  final TextEditingController _searchText = TextEditingController();

  /// The search under way. An answer to any other comes too late: the
  /// customer has searched again, or placed the pin another way.
  Object? _search;

  /// What the last search came to, in words, under the box.
  String? _searchNote;
  bool _searchFailed = false;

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
    onNothing: (bool left) {
      if (mounted) widget.onNoAddress?.call(left);
    },
    onWaiting: (_) {
      if (mounted) _tellWaiting();
    },
  )..mark(widget.point);

  /// What [PickupMap.onWaiting] was told last.
  bool _toldWaiting = false;

  void _tellWaiting() {
    updateKeepAlive();
    // Said under the map too.
    setState(() {});
    final waiting =
        _address.waiting ||
        _search != null ||
        (_locateTimer?.isActive ?? false);
    if (waiting == _toldWaiting) return;
    _toldWaiting = waiting;
    widget.onWaiting?.call(waiting);
  }

  /// A list drops what is scrolled away. Somebody who goes on down the form
  /// still gets the phone's position or the place they asked for, and its
  /// address.
  @override
  bool get wantKeepAlive => _locating || _search != null || _address.waiting;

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
      _report(point);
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
    if (_toldWaiting) {
      // The page can go on without this map, and must not wait for it. A pin
      // whose address was on its way has none now. Told after the frame: a
      // page cannot be rebuilt while this one is being taken down.
      final noAddress = _address.waiting ? widget.onNoAddress : null;
      final waiting = widget.onWaiting;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        noAddress?.call(true);
        waiting?.call(false);
      });
    }
    _locateTimer?.cancel();
    _searchText.dispose();
    _address.dispose();
    _controller?.dispose();
    super.dispose();
  }

  void _report(GeoPoint point) {
    _reported = point;
    widget.onChanged(point);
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
    _report(target);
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
        point != _reported &&
        (target == null ||
            (point.latitude - target.latitude).abs() > 1e-5 ||
            (point.longitude - target.longitude).abs() > 1e-5)) {
      _reported = null;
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

  /// How long a page waits for the phone's position, which is as long as the
  /// phone is given to find it. One that comes later still sets the pin.
  static const Duration _locateLimit = Duration(seconds: 20);
  Timer? _locateTimer;

  /// Asks for permission when it has not been asked, moves the pin to the
  /// phone's position at once, then fills in the address there. Each failure
  /// says why under the map: location off on the phone, permission refused,
  /// or no fix.
  Future<void> _useMyLocation() async {
    _takeOver();
    setState(() {
      _locating = true;
      _locationError = null;
    });
    _locateTimer = Timer(_locateLimit, _tellWaiting);
    _tellWaiting();
    final reading = await ref
        .read(deviceLocationProvider)
        .current(allowLastKnown: true);
    // The customer has placed the pin another way since then.
    if (!mounted || !_locating) return;
    _locateTimer?.cancel();
    setState(() => _locating = false);
    final point = reading.point;
    if (point == null) {
      setState(() => _locationError = reading.missingReason ?? 'unavailable');
      _tellWaiting();
      return;
    }
    _target = point;
    _chosen = true;
    _report(point);
    unawaited(
      _controller?.animateCamera(
        gm.CameraUpdate.newLatLngZoom(_latLng(point), 16),
      ),
    );
    if (widget.onAddress != null) {
      await _address.now(point);
    } else {
      _tellWaiting();
    }
  }

  /// The pin is being placed another way: the search or the position under
  /// way no longer matters, nor does what the last search came to.
  void _takeOver() {
    if (_search == null && _searchNote == null && !_locating) return;
    _locateTimer?.cancel();
    setState(() {
      _search = null;
      _searchNote = null;
      _locating = false;
    });
    _tellWaiting();
  }

  static const Duration _searchLimit = Duration(seconds: 10);

  /// Finds the typed address and puts the pin there. When it finds nothing,
  /// or cannot look, it says so and the pin stays where it is.
  Future<void> _searchAddress() async {
    final l10n = AppLocalizations.of(context);
    final text = addressSearchText(_searchText.text);
    FocusScope.of(context).unfocus();
    final search = Object();
    _locateTimer?.cancel();
    setState(() {
      _search = search;
      _searchNote = null;
      _locating = false;
      _locationError = null;
    });
    _tellWaiting();
    FoundAddress? found;
    var note = l10n.mapSearchTooShort;
    if (text.length >= minAddressSearchLength) {
      try {
        found = await ref
            .read(placesRepositoryProvider)
            .searchAddress(
              text,
              countryCode:
                  widget.countryCode ??
                  ref.read(bootstrapProvider).value?.countryPack.countryCode ??
                  fallbackCountryCode,
              language: Localizations.localeOf(context).languageCode,
            )
            .timeout(_searchLimit);
        note = found == null
            ? l10n.mapSearchNothing
            : l10n.mapSearchFound(found.label);
      } on Object catch (error) {
        note = switch (error) {
          AppError(code: ErrorCodes.network) ||
          TimeoutException() => l10n.errNetwork,
          AppError(code: ErrorCodes.rateLimited) => l10n.mapSearchTooMany,
          _ => l10n.mapSearchUnavailable,
        };
      }
    }
    if (!mounted || search != _search) return;
    setState(() {
      _search = null;
      _searchNote = note;
      _searchFailed = found == null;
    });
    if (found == null) {
      _tellWaiting();
      return;
    }
    final point = found.point;
    // The search answered with the address too. It keeps it while the pin is
    // moved to the right door: looking that spot up would put a neighbour's
    // number over the one the customer typed.
    _address.mark(point, keepWithinMetres: 150);
    _target = point;
    _chosen = true;
    _report(point);
    (widget.onFound ?? widget.onAddress)?.call(found.label);
    _tellWaiting();
    unawaited(
      _controller?.animateCamera(
        gm.CameraUpdate.newLatLngZoom(_latLng(point), 16),
      ),
    );
  }

  Widget _searchBox(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final note = _searchNote;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          key: const ValueKey<String>('map.search'),
          controller: _searchText,
          keyboardType: TextInputType.streetAddress,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.search,
          maxLength: maxAddressSearchLength,
          onSubmitted: (_) => unawaited(_searchAddress()),
          onChanged: (_) {
            if (_searchNote != null) setState(() => _searchNote = null);
          },
          decoration: InputDecoration(
            labelText: l10n.mapSearchLabel,
            hintText: l10n.mapSearchHint,
            counterText: '',
            suffixIcon: _search != null
                ? Padding(
                    padding: const EdgeInsets.all(SSpacing.md),
                    child: SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: l10n.stateLoading,
                      ),
                    ),
                  )
                : IconButton(
                    key: const ValueKey<String>('map.search.go'),
                    tooltip: l10n.mapSearchGo,
                    icon: Icon(
                      Icons.search_rounded,
                      color: theme.colorScheme.primary,
                    ),
                    onPressed: () => unawaited(_searchAddress()),
                  ),
          ),
        ),
        if (note != null) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          // Read out as it appears: nothing else tells somebody who cannot
          // see the map move.
          Semantics(
            liveRegion: true,
            child: Text(
              note,
              key: const ValueKey<String>('map.search.note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: _searchFailed
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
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
    super.build(context);
    updateKeepAlive();
    final pin = _pinArea(context);
    if (!widget.showSearch) return pin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _searchBox(context),
        const SizedBox(height: SSpacing.md),
        pin,
      ],
    );
  }

  /// The map and its pin, or without a maps key the location card.
  Widget _pinArea(BuildContext context) {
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
                  onPointerDown: (_) {
                    _chosen = _touched = true;
                    _takeOver();
                  },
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
              : _address.waiting
              ? l10n.mapFindingAddress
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

/// What the map found, when it says more than the town. "Kigali" is no
/// address: anything typed there has it in it.
String? streetAddress(String found) => found.contains(',') ? found : null;

/// Turns where the map pin comes to rest into an address, for the field
/// beside the map. A lookup waits until the pin has stayed put for
/// [debounce], so dragging the map makes one call and not one per frame, and
/// is skipped when the pin is within [minMoveMetres] of the last address,
/// so the camera settling where it already was costs nothing. Each lookup
/// spends the customer's hourly geocode allowance (`geocode.hourly_per_user`).
/// An answer that arrives after a later lookup is dropped, and one that takes
/// longer than [limit] is not waited for.
class PinAddressLookup {
  PinAddressLookup({
    required this.lookUp,
    required this.onAddress,
    this.onNothing,
    this.onWaiting,
    this.debounce = const Duration(milliseconds: 1200),
    this.limit = const Duration(seconds: 10),
    this.minMoveMetres = 25,
  });

  final Future<String?> Function(GeoPoint point) lookUp;
  final ValueChanged<String> onAddress;

  /// The lookup came back without an address, whatever the reason: whether
  /// the pin had left the spot of the last one, which is then not its
  /// address any more.
  final ValueChanged<bool>? onNothing;

  /// Whether the pin is still waiting for its address: from the moment it
  /// comes to rest on a new spot to the answer for that spot.
  final ValueChanged<bool>? onWaiting;
  final Duration debounce;
  final Duration limit;
  final double minMoveMetres;

  GeoPoint? _addressedAt;
  late double _keepWithin = minMoveMetres;
  Timer? _timer;
  int _request = 0;
  bool _asking = false;
  bool _waiting = false;

  /// What [onWaiting] said last.
  bool get waiting => _waiting;

  bool _near(GeoPoint point) {
    final last = _addressedAt;
    return last != null && metresBetween(last, point) < _keepWithin;
  }

  void _tell() {
    final waiting = _asking || (_timer?.isActive ?? false);
    if (waiting == _waiting) return;
    _waiting = waiting;
    onWaiting?.call(waiting);
  }

  /// [point] already has its address (the saved home address, or one that
  /// was searched for): settling there looks nothing up, and nor does
  /// anywhere [keepWithinMetres] of it. A lookup on its way for the spot
  /// before is dropped, or it would replace that address.
  void mark(GeoPoint? point, {double? keepWithinMetres}) {
    _timer?.cancel();
    _request++;
    _asking = false;
    _addressedAt = point;
    _keepWithin = keepWithinMetres ?? minMoveMetres;
    _tell();
  }

  /// The pin came to rest on [point].
  void settled(GeoPoint point) {
    // Whatever was waiting was for a spot the pin has left.
    _timer?.cancel();
    if (!_near(point)) _timer = Timer(debounce, () => unawaited(now(point)));
    _tell();
  }

  /// Looks up [point] straight away ("Use my location").
  Future<void> now(GeoPoint point) async {
    _timer?.cancel();
    final request = ++_request;
    // Unanswered, the spot asked about last has no address to keep.
    final left = _asking || !_near(point);
    _addressedAt = point;
    _keepWithin = minMoveMetres;
    _asking = true;
    _tell();
    String? label;
    try {
      label = await lookUp(point).timeout(limit);
    } on Object {
      // No geocoder, the allowance spent or no network: the customer types.
      label = null;
    }
    if (request != _request) return;
    _asking = false;
    if (label != null && label.isNotEmpty) {
      onAddress(label);
    } else {
      onNothing?.call(left);
    }
    _tell();
  }

  void dispose() {
    _timer?.cancel();
    _request++;
  }
}
