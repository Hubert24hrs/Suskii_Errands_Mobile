import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Answers the calls behind a created request and a filed proof, and keeps
/// what they were sent.
class _Gateway implements SupabaseGateway {
  final Map<String, Map<String, Object?>> sent =
      <String, Map<String, Object?>>{};

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    sent[function] = args;
    return 'row-1';
  }

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => switch (table) {
    'requests' => <String, dynamic>{
      'id': 'row-1',
      'customer_id': 'c1',
      'is_custom_category': false,
      'description': 'Pick up my package',
      'urgency': 'standard',
      'status': 'draft',
      'pickup_label': 'Opebi Road',
      'currency': 'NGN',
      'created_at': '2026-12-22T09:00:00Z',
      'service_categories': <String, dynamic>{'key': 'parcel_delivery'},
    },
    'proofs' => <String, dynamic>{
      'id': 'row-1',
      'request_id': 'r1',
      'uploaded_by': 'u1',
      'kind': 'photo',
      'storage_path': 'u1/r1/photo.jpg',
      'server_received_at': '2026-12-22T09:00:00Z',
    },
    _ => null,
  };

  @override
  Future<List<Map<String, dynamic>>> selectList(
    String table,
    String columns, {
    String? column,
    Object? value,
    String? inColumn,
    List<Object>? inValues,
    String? ltColumn,
    Object? ltValue,
    String? orderBy,
    bool ascending = true,
    int? limit,
  }) async => const <Map<String, dynamic>>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// C3: a local time prints no offset, so the server read the hour a customer
/// in Lagos picked as UTC and stored it an hour late. The `Z` is checked as
/// well as the instant: on a machine that runs in UTC the instants agree
/// either way.
void main() {
  test('the scheduled time is sent with its offset', () async {
    final gateway = _Gateway();
    final picked = DateTime(2026, 12, 23, 10);
    await SupabaseRequestRepository(gateway).createRequest(
      CreateRequestInput(
        categoryId: 'parcel_delivery',
        description: 'Pick up my package',
        pickup: const PlaceRef(label: 'Opebi Road'),
        scheduledAt: picked,
      ),
      idempotencyKey: 'k1',
    );
    final sent = gateway.sent['create_request']!['p_scheduled_at']! as String;
    expect(sent, endsWith('Z'));
    expect(DateTime.parse(sent).isAtSameMomentAs(picked), isTrue);
  });

  test('the time a proof photo was taken is sent with its offset', () async {
    final gateway = _Gateway();
    final taken = DateTime(2026, 12, 23, 10, 15);
    await SupabaseJobProgressRepository(gateway).submitProof(
      jobId: 'r1',
      kind: ProofKind.photo,
      storagePath: 'u1/r1/photo.jpg',
      idempotencyKey: 'k1',
      capturedAt: taken,
    );
    final sent =
        gateway.sent['submit_proof']!['p_device_captured_at']! as String;
    expect(sent, endsWith('Z'));
    expect(DateTime.parse(sent).isAtSameMomentAs(taken), isTrue);
  });
}
