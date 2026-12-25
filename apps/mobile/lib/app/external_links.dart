import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens an https URL outside the app (hosted checkout, legal pages).
/// Anything that is not https is refused: a checkout URL comes from the
/// server, and the one thing it must never be is a scheme that runs
/// something on the device. Returns false when nothing was opened.
Future<bool> openExternalUrl(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// [openExternalUrl], replaced in tests.
final externalUrlProvider = Provider<Future<bool> Function(String url)>(
  (ref) => openExternalUrl,
);

/// Suskii on Google Play, where "please update" sends people. The app opens in
/// the Play Store app, or in the browser on a phone without it.
const String playStoreUrl =
    'https://play.google.com/store/apps/details?id=com.suskiierrands.app';

/// A place on Google Maps, by its documented link: it opens the app, or the
/// browser on a phone without it.
String mapPlaceUrl(GeoPoint at) =>
    'https://www.google.com/maps/search/?api=1&query=${_coordinates(at)}';

/// The way to [to] from wherever the phone is, on Google Maps.
String mapDirectionsUrl(GeoPoint to) =>
    'https://www.google.com/maps/dir/?api=1&destination=${_coordinates(to)}';

// Fixed decimals: a number close to zero would print as 1e-7.
String _coordinates(GeoPoint at) =>
    '${at.latitude.toStringAsFixed(6)},${at.longitude.toStringAsFixed(6)}';

/// Opens the mail app addressed to [email]. Returns false when unavailable.
Future<bool> openEmail(String email) async {
  if (!email.contains('@')) return false;
  return launchUrl(Uri(scheme: 'mailto', path: email));
}
