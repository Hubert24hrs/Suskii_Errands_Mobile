import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// DisputeRepository over Supabase. Reads go through `my_disputes` and
/// `get_my_dispute`, which answer either side of the job (a provider's worker
/// included) in that side's own terms: which amounts it may see, its own
/// evidence and only a count of the other side's. `open_dispute` freezes the
/// payout and starts the SLA server-side.
class SupabaseDisputeRepository implements DisputeRepository {
  SupabaseDisputeRepository(this._gateway);

  final SupabaseGateway _gateway;

  /// Private: each side uploads into its own folder and reads only that.
  static const String evidenceBucket = 'dispute-evidence';

  @override
  Future<List<Dispute>> getMyDisputes() async {
    final result = await _gateway.rpc('my_disputes', <String, Object?>{
      'p_limit': 50,
    });
    return (result as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<dynamic, dynamic>>()
        .map((row) => disputeFromPartyJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  @override
  Future<Dispute> getDispute(String disputeId) async {
    final result = await _gateway.rpc('get_my_dispute', <String, Object?>{
      'p_dispute_id': disputeId,
    });
    if (result is! Map) throw const AppError(ErrorCodes.disputeNotFound);
    return disputeFromPartyJson(Map<String, dynamic>.from(result));
  }

  /// The table stream is only the tick: `disputes` is readable by every
  /// participant, and the view itself comes from `get_my_dispute`.
  @override
  Stream<Dispute?> watchDispute(String jobId) => _gateway
      .streamRows(
        'disputes',
        columns: 'id, created_at, status',
        filterColumn: 'request_id',
        filterValue: jobId,
        topics: <String>['job:$jobId'],
      )
      .asyncMap((rows) async {
        if (rows.isEmpty) return null;
        rows.sort(
          (a, b) =>
              (a['created_at'] as String).compareTo(b['created_at'] as String),
        );
        return getDispute(SupabaseGateway.asId(rows.last['id']));
      });

  @override
  Future<Dispute> openDispute({
    required String jobId,
    required String reasonKey,
    required String idempotencyKey,
    String? details,
    List<String> evidencePaths = const <String>[],
  }) async {
    final id = await _gateway.rpc('open_dispute', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_reason_code': disputeReasonToWire(reasonKey),
      'p_description': details,
    });
    final disputeId = SupabaseGateway.asId(id);
    // Evidence uploads are separate rows (submit_dispute_evidence) — attach
    // any paths the caller already has.
    for (final path in evidencePaths) {
      await _gateway.rpc('submit_dispute_evidence', <String, Object?>{
        'p_idempotency_key': '$idempotencyKey:evidence:$path',
        'p_dispute_id': disputeId,
        'p_kind': 'photo',
        'p_storage_path': path,
      });
    }
    return getDispute(disputeId);
  }

  @override
  Future<void> submitEvidencePhoto({
    required String disputeId,
    required String clientUuid,
    required List<int> bytes,
    required String contentType,
  }) async {
    final userId = _gateway.currentAuthUserId;
    if (userId == null) throw const AppError(ErrorCodes.unauthenticated);
    final path = disputeEvidencePath(
      disputeId,
      userId,
      clientUuid,
      contentType,
    );
    // Objects cannot be overwritten or deleted by a client, so an object
    // already at this name is this photo from an attempt whose answer was
    // lost: file it under the same key rather than fail.
    await _gateway.uploadBinary(
      evidenceBucket,
      path,
      bytes,
      contentType: contentType,
      existingIsUploaded: true,
    );
    await _gateway.rpc('submit_dispute_evidence', <String, Object?>{
      'p_idempotency_key': disputeEvidenceKey(disputeId, clientUuid),
      'p_dispute_id': disputeId,
      'p_kind': 'photo',
      'p_storage_path': path,
    });
  }

  @override
  Future<void> submitEvidenceNote({
    required String disputeId,
    required String note,
    required String idempotencyKey,
  }) async {
    await _gateway.rpc('submit_dispute_evidence', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_dispute_id': disputeId,
      'p_kind': 'note',
      'p_note': note,
    });
  }

  @override
  Future<void> withdrawDispute({
    required String disputeId,
    required String idempotencyKey,
  }) async {
    await _gateway.rpc('withdraw_dispute', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_dispute_id': disputeId,
    });
  }
}
