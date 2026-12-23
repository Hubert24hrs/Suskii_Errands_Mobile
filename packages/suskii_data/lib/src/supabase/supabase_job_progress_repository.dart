import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// JobProgressRepository over Supabase: the provider's status transitions,
/// completion confirmation, handover PINs and proofs all go through the
/// contract RPCs (the server owns the state machine, PIN attempt limits and
/// proof gating). The two steps answer nothing: the errand's own stream shows
/// where it is now, and a read that failed afterwards would report a step
/// that was taken as one that was not.
class SupabaseJobProgressRepository implements JobProgressRepository {
  SupabaseJobProgressRepository(this._gateway);

  final SupabaseGateway _gateway;

  static const String _proofColumns =
      'id, request_id, uploaded_by, kind, storage_path, device_point, '
      'device_captured_at, server_received_at';

  @override
  Future<void> requestStatusChange(
    String jobId,
    JobStatus target, {
    required String idempotencyKey,
    GeoPoint? location,
    String? reasonCode,
  }) => _gateway.rpc('set_job_status', <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_request_id': jobId,
    'p_target': jobStatusToWire(target),
    'p_reason_code': reasonCode,
    'p_lat': location?.latitude,
    'p_lng': location?.longitude,
  });

  @override
  Future<void> confirmCompletion(
    String jobId, {
    required String idempotencyKey,
  }) => _gateway.rpc('confirm_completion', <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_request_id': jobId,
  });

  @override
  Future<PriceBreakdown?> getJobEarnings(String jobId) async {
    final rows = List<Map<String, dynamic>>.from(
      await _gateway.rpc('get_job_earnings', <String, Object?>{
        'p_request_ids': <String>[jobId],
      }) as List<dynamic>,
    );
    return rows.isEmpty ? null : breakdownFromJobRow(rows.first);
  }

  @override
  Future<PinVerificationResult> verifyHandoverPin(
    String jobId,
    String pin, {
    required HandoverPinKind kind,
    required String idempotencyKey,
  }) async {
    final result = await _gateway.rpc('verify_pin', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_pin': pin,
      'p_kind': kind.name,
    });
    return pinVerificationFromWire(result);
  }

  @override
  Future<String> revealHandoverPin(
    String jobId, {
    required HandoverPinKind kind,
  }) async {
    final pin = await _gateway.rpc('reveal_job_pin', <String, Object?>{
      'p_request_id': jobId,
      'p_kind': kind.name,
    });
    return pin as String;
  }

  @override
  Future<Proof> submitProof({
    required String jobId,
    required ProofKind kind,
    required String storagePath,
    required String idempotencyKey,
    DateTime? capturedAt,
    double? lat,
    double? lng,
  }) async {
    final id = await _gateway.rpc('submit_proof', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_kind': kind.name,
      'p_storage_path': storagePath,
      'p_device_captured_at': capturedAt?.toUtc().toIso8601String(),
      'p_lat': lat,
      'p_lng': lng,
    });
    final row = await _gateway.selectSingle(
      'proofs',
      _proofColumns,
      column: 'id',
      value: SupabaseGateway.asId(id),
    );
    if (row == null) throw const AppError(ErrorCodes.unknown);
    return proofFromRow(row);
  }

  @override
  Future<List<Proof>> getProofs(String jobId) async {
    final rows = await _gateway.selectList(
      'proofs',
      _proofColumns,
      column: 'request_id',
      value: jobId,
      orderBy: 'server_received_at',
    );
    return rows.map(proofFromRow).toList(growable: false);
  }
}
