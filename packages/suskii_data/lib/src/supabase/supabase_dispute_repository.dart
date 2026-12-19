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

  /// What `submit_dispute_evidence` answers about a photo that a person can
  /// act on.
  static const Set<String> _evidenceRefusals = <String>{
    ErrorCodes.evidenceWindowClosed,
    ErrorCodes.evidenceLimitReached,
    ErrorCodes.evidenceNotUploaded,
  };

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
        // updated_at moves when an officer asks this side a question, which
        // changes nothing else on the row.
        columns: 'id, created_at, status, updated_at',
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
    Future<void> file() async {
      await _gateway.rpc('submit_dispute_evidence', <String, Object?>{
        'p_idempotency_key': disputeEvidenceKey(disputeId, clientUuid),
        'p_dispute_id': disputeId,
        'p_kind': 'photo',
        'p_storage_path': path,
      });
    }

    try {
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
    } on StorageRefusedError {
      // The bucket refuses once this side's window has closed, its photos are
      // all filed or this person has stored too many files, and it refuses
      // before it looks for a duplicate: a retry of a photo filed on the last
      // free slot, whose answer was lost, ends here too. The function knows
      // which it is, so it is asked once, under the same key and name.
      try {
        await file();
      } on AppError catch (error) {
        if (_evidenceRefusals.contains(error.code)) rethrow;
        throw const AppError(ErrorCodes.unknown);
      }
      return;
    }
    await file();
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
