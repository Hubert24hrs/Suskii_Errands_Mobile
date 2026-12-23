import 'dart:async';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_error_mapping.dart';
import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// BootstrapRepository over Supabase: cold-start payload from the
/// `get_bootstrap` RPC plus the unread-notification count, and live
/// notifications from the `notifications` table stream (RLS scopes rows to
/// the signed-in user).
class SupabaseBootstrapRepository implements BootstrapRepository {
  SupabaseBootstrapRepository(this._gateway, {this.timeout = defaultTimeout});

  /// How long a cold start waits for the whole bootstrap before failing with
  /// ERR_NETWORK, the offline path. No request below this has a deadline, so
  /// a backend that takes the connection and never answers held the splash
  /// indefinitely (2026-11-29/30).
  static const Duration defaultTimeout = Duration(seconds: 20);

  final SupabaseGateway _gateway;
  final Duration timeout;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    try {
      return await _load(countryCode).timeout(timeout);
    } on TimeoutException catch (error) {
      throw mapSupabaseError(error);
    }
  }

  Future<AppBootstrap> _load(String? countryCode) async {
    var payload = await _fetch(countryCode);
    var packMap = payload['country_pack'] as Map<String, dynamic>?;
    // Only the open ones are listed.
    final countries = (payload['countries'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    String? closedCountry;
    if (packMap == null) {
      // A first run has no profile, and its phone may be in no country Suskii
      // knows or in one that is not open: show the first open one rather than
      // failing (audit 2026-09-27 Y.26), and say which was asked for. Only a
      // country list with nothing open is an error.
      final own = (payload['user'] as Map<String, dynamic>?)?['country_code'];
      if (own == null) closedCountry = countryCode?.toUpperCase();
      final fallback = countries
          .where((c) => c['status'] == 'live')
          .followedBy(countries)
          .map((c) => c['code'] as String?)
          .whereType<String>()
          .firstOrNull;
      if (fallback == null || fallback == countryCode?.toUpperCase()) {
        throw const AppError(ErrorCodes.countryDisabled);
      }
      payload = await _fetch(fallback);
      packMap = payload['country_pack'] as Map<String, dynamic>?;
      if (packMap == null) throw const AppError(ErrorCodes.countryDisabled);
    }
    final config =
        payload['remote_config'] as Map<String, dynamic>? ?? const {};
    final pack = packMap['code'] as String;
    final cities = await _gateway.selectList(
      'cities',
      'code, name',
      column: 'country_code',
      value: pack,
    );
    final userMap = payload['user'] as Map<String, dynamic>?;
    return AppBootstrap(
      countryPack: countryPackFromBootstrap(
        packMap,
        launchCities: cities
            .map((row) => row['name'] as String)
            .toList(growable: false),
        serviceAreas: serviceAreasFromRows(cities),
      ),
      featureFlags:
          (payload['feature_flags'] as Map<String, dynamic>? ?? const {}).map(
            (key, value) => MapEntry(key, value == true),
          ),
      voiceLanguages:
          (config['voice_languages'] as Map<String, dynamic>? ?? const {}).map(
            (key, value) => MapEntry(key, value == true),
          ),
      minSupportedAppVersion:
          payload['min_supported_app_version'] as String? ?? '0.0.0',
      // Signed out there is no inbox, and `anon` holds no grant on
      // `notifications`: asking anyway failed a first run on a real backend
      // (the mock never noticed).
      unreadNotifications: _gateway.currentAuthUserId == null
          ? 0
          : await _gateway.countRows('notifications', isNullColumn: 'read_at'),
      serverTime: SupabaseGateway.asTimestamp(payload['server_time']),
      user: userMap == null ? null : appUserFromProfileRow(userMap),
      accountDeletionScheduledFor: userMap?['deletion_scheduled_for'] == null
          ? null
          : SupabaseGateway.asTimestamp(userMap!['deletion_scheduled_for']),
      closedCountry: closedCountry,
      openCountries: countries
          .map((c) => c['code'] as String?)
          .whereType<String>()
          .toList(growable: false),
      floatAutoApproveHours: positiveConfigInt(
        config['float_auto_approve_hours'],
        fallback: 24,
      ),
      floatTopUpMaxBps: positiveConfigInt(
        config['float_top_up_max_bps'],
        fallback: 10000,
      ),
      // No server source yet without an N+1 over requests — tracked in
      // HANDOFF as an M9 follow-up (candidate change request: an
      // active_job_banner field in get_bootstrap), so the banner is absent.
    );
  }

  Future<Map<String, dynamic>> _fetch(String? countryCode) async {
    final raw = await _gateway.rpc('get_bootstrap', <String, Object?>{
      'p_country_code': countryCode?.toUpperCase(),
    });
    return raw as Map<String, dynamic>;
  }

  @override
  Stream<AppNotification> watchNotifications() => _gateway
      .streamRows(
        'notifications',
        topics: <String>['user:${_gateway.currentAuthUserId}'],
        every: const Duration(seconds: 30),
      )
      .asyncExpand(
        (rows) => Stream.fromIterable(rows.map(appNotificationFromRow)),
      );
}
