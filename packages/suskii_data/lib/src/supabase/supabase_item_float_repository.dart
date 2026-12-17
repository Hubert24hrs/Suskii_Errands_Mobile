import 'dart:async';

import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// The goods money on a job: the float on `requests`, the receipt on `jobs`
/// and the top-up in `float_top_ups`, all three readable by the job's two
/// participants. Writes go through `submit_float_receipt`,
/// `approve_float_receipt`, `request_float_top_up` and
/// `respond_float_top_up`.
class SupabaseItemFloatRepository implements ItemFloatRepository {
  SupabaseItemFloatRepository(this._gateway);

  final SupabaseGateway _gateway;

  /// The caller's own writes: look again at once instead of on the next tick.
  final StreamController<void> _wrote = StreamController<void>.broadcast();

  @override
  Stream<ItemFloat?> watchItemFloat(String jobId) {
    final userId = _gateway.currentAuthUserId;
    return _gateway
        .refreshes(
          // The job channel carries status moves; a receipt or a top-up
          // notifies the other side on their own topic.
          topics: <String>['job:$jobId', if (userId != null) 'user:$userId'],
          nudges: _wrote.stream,
        )
        .asyncMap((_) => _load(jobId))
        .distinct();
  }

  Future<ItemFloat?> _load(String jobId) async {
    final request = await _gateway.selectSingle(
      'requests',
      'id, item_float_minor, currency',
      column: 'id',
      value: jobId,
    );
    if (request == null || request['item_float_minor'] == null) return null;
    final job = await _gateway.selectSingle(
      'jobs',
      'request_id, currency, item_float_spent_minor, item_float_receipt_path, '
          'item_float_approved_at, item_float_released_minor, completed_at, '
          'item_float_submitted_at',
      column: 'request_id',
      value: jobId,
    );
    final topUp = await _gateway.selectSingle(
      'float_top_ups',
      'id, request_id, float_minor, spent_minor, amount_minor, currency, '
          'receipt_path, status, payment_id, respond_by, responded_at, '
          'paid_at, created_at',
      column: 'request_id',
      value: jobId,
    );
    return itemFloatFromRows(
      jobId: jobId,
      request: request,
      job: job,
      topUp: topUp,
    );
  }

  @override
  Future<void> submitReceipt({
    required String jobId,
    required Money spent,
    required String? receiptPath,
    required String idempotencyKey,
  }) async {
    // A receipt of nothing sends its null: the argument has no default, so
    // leaving it out would match no function at all.
    await _gateway.rpc('submit_float_receipt', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_spent_minor': spent.minorUnits,
      'p_storage_path': receiptPath,
    }, true);
    _wrote.add(null);
  }

  @override
  Future<void> approveReceipt(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await _gateway.rpc('approve_float_receipt', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
    });
    _wrote.add(null);
  }

  @override
  Future<String> requestTopUp({
    required String jobId,
    required Money spent,
    required String receiptPath,
    required String idempotencyKey,
  }) async {
    final id = await _gateway.rpc('request_float_top_up', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': jobId,
      'p_spent_minor': spent.minorUnits,
      'p_receipt_path': receiptPath,
    });
    _wrote.add(null);
    return SupabaseGateway.asId(id);
  }

  @override
  Future<String?> respondToTopUp({
    required String topUpId,
    required bool approve,
    required String idempotencyKey,
  }) async {
    final paymentId = await _gateway.rpc(
      'respond_float_top_up',
      <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_top_up_id': topUpId,
        'p_approve': approve,
      },
    );
    _wrote.add(null);
    return paymentId == null ? null : SupabaseGateway.asId(paymentId);
  }
}
