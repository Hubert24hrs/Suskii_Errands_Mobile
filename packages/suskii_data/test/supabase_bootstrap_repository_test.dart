import 'dart:async';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// A gateway whose `get_bootstrap` and `cities` reads either answer at once
/// or never answer at all: a backend that accepts the connection and then
/// says nothing, as on 2026-11-29/30.
class _Gateway implements SupabaseGateway {
  _Gateway({this.rpcAnswers = true, this.citiesAnswer = true});

  final bool rpcAnswers;
  final bool citiesAnswer;

  @override
  String? get currentAuthUserId => null;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    if (!rpcAnswers) return Completer<dynamic>().future;
    return <String, dynamic>{
      'country_pack': <String, dynamic>{
        'code': 'NG',
        'status': 'live',
        'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
      },
      'server_time': '2026-11-30T07:00:00Z',
    };
  }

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
  }) async {
    if (!citiesAnswer) return Completer<List<Map<String, dynamic>>>().future;
    return <Map<String, dynamic>>[
      <String, dynamic>{'code': 'LOS', 'name': 'Lagos'},
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const timeout = Duration(milliseconds: 50);
  final network = isA<AppError>().having(
    (AppError e) => e.code,
    'code',
    ErrorCodes.network,
  );

  test('the cold-start deadline is twenty seconds', () {
    expect(
      SupabaseBootstrapRepository.defaultTimeout,
      const Duration(seconds: 20),
    );
  });

  test('a backend that never answers fails as offline, not a hang', () async {
    final repository = SupabaseBootstrapRepository(
      _Gateway(rpcAnswers: false),
      timeout: timeout,
    );
    await expectLater(
      repository.getBootstrap(countryCode: 'NG'),
      throwsA(network),
    );
  });

  test('the deadline covers the whole bootstrap, not only the RPC', () async {
    final repository = SupabaseBootstrapRepository(
      _Gateway(citiesAnswer: false),
      timeout: timeout,
    );
    await expectLater(
      repository.getBootstrap(countryCode: 'NG'),
      throwsA(network),
    );
  });

  test('a backend that answers in time still bootstraps', () async {
    final boot = await SupabaseBootstrapRepository(
      _Gateway(),
      timeout: timeout,
    ).getBootstrap(countryCode: 'NG');
    expect(boot.countryPack.countryCode, 'NG');
    expect(boot.countryPack.launchCities, <String>['Lagos']);
  });
}
