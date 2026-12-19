import 'package:supabase/supabase.dart' show StorageException;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// Storage and the one function behind a dispute photo.
class _Gateway implements SupabaseGateway {
  Object? uploadFails;
  Object? fileFails;
  final List<String> uploads = <String>[];
  final List<Map<String, Object?>> filed = <Map<String, Object?>>[];

  @override
  String? get currentAuthUserId => 'u1';

  @override
  Future<void> uploadBinary(
    String bucket,
    String path,
    List<int> bytes, {
    required String contentType,
    bool existingIsUploaded = false,
  }) async {
    uploads.add(path);
    final failure = uploadFails;
    if (failure != null) throw failure;
  }

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'submit_dispute_evidence');
    filed.add(args);
    final failure = fileFails;
    if (failure != null) throw failure;
    return 'evidence-1';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Gateway gateway;
  late SupabaseDisputeRepository repo;

  setUp(() {
    gateway = _Gateway();
    repo = SupabaseDisputeRepository(gateway);
  });

  Future<void> send() => repo.submitEvidencePhoto(
    disputeId: 'd1',
    clientUuid: 'c-1',
    bytes: const <int>[1, 2, 3],
    contentType: 'image/jpeg',
  );

  Matcher code(String c) =>
      throwsA(isA<AppError>().having((AppError e) => e.code, 'code', c));

  test('a photo is stored, then filed under its own key and name', () async {
    await send();
    expect(gateway.uploads, <String>['d1/u1/c-1.jpg']);
    expect(
      gateway.filed.single['p_idempotency_key'],
      disputeEvidenceKey('d1', 'c-1'),
    );
    expect(gateway.filed.single['p_storage_path'], 'd1/u1/c-1.jpg');
  });

  group('when the bucket refuses the photo', () {
    setUp(() => gateway.uploadFails = const StorageRefusedError());

    test('a photo an earlier attempt filed reads as filed', () async {
      // The last free slot, filed by an attempt whose answer was lost: the
      // bucket refuses before it would have said "duplicate", and the same
      // key replays the filing.
      await send();
      expect(gateway.filed, hasLength(1));
      expect(
        gateway.filed.single['p_idempotency_key'],
        disputeEvidenceKey('d1', 'c-1'),
      );
      expect(gateway.filed.single['p_storage_path'], 'd1/u1/c-1.jpg');
    });

    for (final reason in <String>[
      ErrorCodes.evidenceWindowClosed,
      ErrorCodes.evidenceLimitReached,
      ErrorCodes.evidenceNotUploaded,
    ]) {
      test('the server says why: $reason', () async {
        gateway.fileFails = AppError(reason);
        await expectLater(send(), code(reason));
        expect(gateway.filed, hasLength(1));
      });
    }

    test('anything else is a failed upload, never a permission', () async {
      gateway.fileFails = const AppError(ErrorCodes.permissionDenied);
      await expectLater(send(), code(ErrorCodes.unknown));
      gateway.fileFails = const AppError(ErrorCodes.network);
      await expectLater(send(), code(ErrorCodes.unknown));
    });
  });

  test('any other upload failure is passed on and nothing is filed', () async {
    gateway.uploadFails = const AppError(ErrorCodes.network);
    await expectLater(send(), code(ErrorCodes.network));
    expect(gateway.filed, isEmpty);
  });

  test('a refusal stays an unknown failure for every other caller', () {
    expect(const StorageRefusedError().code, ErrorCodes.unknown);
  });

  test('storage refusing a write is recognised in either form', () {
    expect(
      isStorageRefusal(
        const StorageException('Unauthorized', statusCode: '403'),
      ),
      isTrue,
    );
    expect(
      isStorageRefusal(
        const StorageException(
          'new row violates row-level security policy',
          statusCode: '400',
        ),
      ),
      isTrue,
    );
    expect(
      isStorageRefusal(
        const StorageException(
          'The resource already exists',
          statusCode: '409',
        ),
      ),
      isFalse,
    );
    expect(
      isStorageRefusal(
        const StorageException('invalid_mime_type', statusCode: '400'),
      ),
      isFalse,
    );
  });
}
