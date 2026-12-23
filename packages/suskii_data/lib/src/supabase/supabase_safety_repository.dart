import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// SafetyRepository over Supabase. `raise_sos` records the incident and puts
/// it on the safety console (`ops:sos`); nothing is sent to a partner or to
/// trusted contacts (20261220170000). The client renders the alert from the
/// RLS-scoped `sos_incidents` rows, which show an alert only to the person
/// who raised it and to staff, refreshed on that person's own `user:` topic.
class SupabaseSafetyRepository implements SafetyRepository {
  SupabaseSafetyRepository(this._gateway);

  final SupabaseGateway _gateway;

  static const String _columns =
      'id, request_id, raised_by, point, status, trusted_contacts_notified, '
      'created_at, resolved_at';

  @override
  Future<SosAlert> triggerSos({
    required String jobId,
    required String idempotencyKey,
    GeoPoint? location,
  }) async {
    // PostGIS wraps an out-of-range pair into a real but wrong place rather
    // than refusing it, and a wrong place is worse than none.
    final point =
        location != null &&
            location.latitude.abs() <= 90 &&
            location.longitude.abs() <= 180
        ? location
        : null;
    final id = await _gateway.rpc('raise_sos', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_lat': point?.latitude,
      'p_lng': point?.longitude,
    });
    final row = await _gateway.selectSingle(
      'sos_incidents',
      _columns,
      column: 'id',
      value: SupabaseGateway.asId(id),
    );
    if (row == null) throw const AppError(ErrorCodes.unknown);
    return sosAlertFromRow(row);
  }

  @override
  Stream<SosAlert?> watchActiveSos(String jobId) {
    final uid = _gateway.currentAuthUserId;
    return _gateway
        .streamRows(
          'sos_incidents',
          columns: _columns,
          filterColumn: 'request_id',
          filterValue: jobId,
          // The server sends `sos.raised` and `sos.updated` to the raiser's
          // own topic, and nothing about an SOS on `job:`.
          topics: <String>[if (uid != null) 'user:$uid'],
        )
        .map((rows) {
          // RLS returns nobody else's alert, except to a participant who is
          // also staff; this sheet is about the person's own.
          final own = rows.where((r) => r['raised_by'] == uid).toList();
          if (own.isEmpty) return null;
          own.sort(
            (a, b) => (a['created_at'] as String).compareTo(
              b['created_at'] as String,
            ),
          );
          final latest = sosAlertFromRow(own.last);
          return latest.status == SosStatus.active ? latest : null;
        });
  }

  @override
  Future<TripShare> createTripShareLink(
    String jobId, {
    required String idempotencyKey,
  }) async {
    // `{share_id, token, url, expires_at}` (CR-20260923-01, contracts 2.0.0).
    Future<Map<String, dynamic>> ask(String key) async =>
        Map<String, dynamic>.from(
          await _gateway.rpc('create_trip_share', <String, Object?>{
            'p_idempotency_key': key,
            'p_request_id': jobId,
          }) as Map,
        );
    var share = await ask(idempotencyKey);
    // A link is told once. When its answer was lost, nobody has it, so this
    // makes another.
    if (share['share_id'] != null && share['token'] == null) {
      share = await ask(newIdempotencyKey());
    }
    // No url while the server has no address for the page: nothing to hand
    // somebody.
    final url = share['url'] as String?;
    if (url == null || url.isEmpty) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    return TripShare(
      id: share['share_id'].toString(),
      url: url,
      expiresAt: SupabaseGateway.asTimestamp(share['expires_at']),
    );
  }

  @override
  Future<void> stopTripShare(String shareId) => _gateway.rpc(
    'revoke_trip_share',
    <String, Object?>{'p_share_id': shareId},
  );

  @override
  Future<void> reportUser({
    required String userId,
    required String requestId,
    required UserReportReason reason,
    required String idempotencyKey,
    String? details,
  }) => _gateway.rpc('report_user', <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_reason_code': reason.wire,
    'p_subject_user_id': userId,
    'p_request_id': requestId,
    'p_details': details,
  });

  @override
  Future<void> blockUser(String userId, {UserReportReason? reason}) =>
      _gateway.rpc('block_user', <String, Object?>{
        'p_user_id': userId,
        'p_reason_code': reason?.wire,
      });

  @override
  Future<void> unblockUser(String userId) =>
      _gateway.rpc('unblock_user', <String, Object?>{'p_user_id': userId});

  @override
  Future<bool> hasBlocked(String userId) async {
    final uid = _gateway.currentAuthUserId;
    if (uid == null) return false;
    // Named by the blocker as well: staff may read other people's blocks.
    final rows = await _gateway.selectList(
      'blocks',
      'blocked_id',
      column: 'blocker_id',
      value: uid,
      inColumn: 'blocked_id',
      inValues: <Object>[userId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }
}
