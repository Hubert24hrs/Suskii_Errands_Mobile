import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:supabase/supabase.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The real gateway, and a server that answers the next reading of the list
/// the way the test says.
class _Gateway extends SupabaseGateway {
  _Gateway()
    : super(SupabaseClient('https://project.supabase.co', 'publishable'));

  late Future<dynamic> Function() list;

  @override
  String? get currentAuthUserId => 'user-1';

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) => list();

  @override
  Future<Map<String, dynamic>?> selectSingle(
    String table,
    String columns, {
    required String column,
    required Object value,
  }) async => null;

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
  }) async => <Map<String, dynamic>>[];

  void answers(String status) => list = () async => <Map<String, dynamic>>[
    <String, dynamic>{'kind': 'government_id', 'status': status},
  ];

  void fails() => list = () async => throw const AppError(ErrorCodes.network);

  void hangs() => list = () => Completer<dynamic>().future;
}

/// The page of the documents reads its list every 15 seconds. One reading
/// that failed ended it, and the page stood still on an error.
void main() {
  late _Gateway gateway;
  setUp(() => gateway = _Gateway());

  /// What the page hears: a status of the one step, or the code of an error.
  List<Object?> listen(FakeAsync time) {
    final heard = <Object?>[];
    final page = SupabaseProviderKycRepository(gateway)
        .watchKycProfile()
        .listen(
          (profile) => heard.add(profile.steps.single.status),
          onError: (Object error) => heard.add((error as AppError).code),
        );
    addTearDown(page.cancel);
    time.flushMicrotasks();
    return heard;
  }

  test('a reading that fails is skipped, and the next one comes', () {
    fakeAsync((time) {
      gateway.answers('in_review');
      final heard = listen(time);
      expect(heard, <Object?>[KycStepStatus.inReview]);
      gateway.fails();
      time.elapse(const Duration(seconds: 15));
      expect(heard, hasLength(1));
      gateway.answers('verified');
      time.elapse(const Duration(seconds: 15));
      expect(heard, <Object?>[KycStepStatus.inReview, KycStepStatus.verified]);
    });
  });

  test('and so is one that never ends', () {
    fakeAsync((time) {
      gateway.answers('in_review');
      final heard = listen(time);
      gateway.hangs();
      time.elapse(const Duration(seconds: 15));
      gateway.answers('rejected');
      time.elapse(const Duration(seconds: 29));
      expect(heard, hasLength(1));
      time.elapse(const Duration(seconds: 1));
      expect(heard.last, KycStepStatus.rejected);
    });
  });

  test('the first one that fails is said, and the next one still comes', () {
    fakeAsync((time) {
      gateway.fails();
      final heard = listen(time);
      expect(heard, <Object?>[ErrorCodes.network]);
      gateway.answers('in_review');
      time.elapse(const Duration(seconds: 15));
      expect(heard.last, KycStepStatus.inReview);
    });
  });

  test('a first one that never ends is no connection', () {
    fakeAsync((time) {
      gateway.hangs();
      final heard = listen(time);
      time.elapse(const Duration(seconds: 30));
      expect(heard, <Object?>[ErrorCodes.network]);
    });
  });
}
