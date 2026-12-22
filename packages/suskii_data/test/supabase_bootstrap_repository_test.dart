import 'dart:async';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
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

/// `get_bootstrap` as the server answers it: for the account's own country
/// before the one asked for, no pack while that country is not open, and only
/// the open countries listed. With [ownStays] an account keeps the pack of
/// its own country once that is closed.
class _Countries extends _Gateway {
  _Countries({
    required this.open,
    this.signedIn = false,
    this.own,
    this.ownStays = false,
  });

  final List<String> open;
  final bool signedIn;
  final String? own;
  final bool ownStays;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    final country = own ?? args['p_country_code'];
    return <String, dynamic>{
      'user': signedIn
          ? <String, dynamic>{'id': 'user-a', 'country_code': own}
          : null,
      'country_pack': open.contains(country) || (ownStays && country == own)
          ? <String, dynamic>{
              'code': country,
              'status': open.contains(country) ? 'live' : 'disabled',
              'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
            }
          : null,
      'countries': <Map<String, dynamic>>[
        for (final code in open)
          <String, dynamic>{'code': code, 'status': 'live'},
      ],
      'server_time': '2026-12-22T09:00:00Z',
    };
  }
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

  // Before, a phone in a country that is not open silently got the first open
  // one: its owner signed up there without being told (owner, 2026-12-22).
  group('a country that is not open', () {
    Future<AppBootstrap> boot(_Countries server, String? asked) =>
        SupabaseBootstrapRepository(
          server,
          timeout: timeout,
        ).getBootstrap(countryCode: asked);

    test('is named, beside the pack of the first open one', () async {
      final answer = await boot(_Countries(open: <String>['NG', 'RW']), 'gh');
      expect(answer.closedCountry, 'GH');
      expect(answer.countryPack.countryCode, 'NG');
      expect(answer.openCountries, <String>['NG', 'RW']);
    });

    test('is not named once it is open, with no new app', () async {
      final answer = await boot(_Countries(open: <String>['GH', 'NG']), 'gh');
      expect(answer.closedCountry, isNull);
      expect(answer.countryPack.countryCode, 'GH');
      expect(answer.openCountries, <String>['GH', 'NG']);
    });

    test('is not named when the phone named no country', () async {
      final answer = await boot(_Countries(open: <String>['NG']), null);
      expect(answer.closedCountry, isNull);
      expect(answer.countryPack.countryCode, 'NG');
    });

    test('means nothing to an account that has its own country', () async {
      final answer = await boot(
        _Countries(open: <String>['NG'], signedIn: true, own: 'NG'),
        'GH',
      );
      expect(answer.closedCountry, isNull);
      expect(answer.user?.countryCode, 'NG');
    });

    test('is named to an account that has none yet', () async {
      final answer = await boot(
        _Countries(open: <String>['NG'], signedIn: true),
        'GH',
      );
      expect(answer.closedCountry, 'GH');
      expect(answer.countryPack.countryCode, 'NG');
    });

    test('closed under an account, it is said, and never swapped for an open '
        'one with other money and other emergency numbers', () async {
      await expectLater(
        boot(_Countries(open: <String>['NG'], signedIn: true, own: 'RW'), 'RW'),
        throwsA(
          isA<AppError>().having(
            (AppError e) => e.code,
            'code',
            ErrorCodes.countryDisabled,
          ),
        ),
      );
    });

    // What RB-08 asks for: closing a country strands nobody halfway.
    test('and the account goes on in it as soon as the server says it may, '
        'with no new app', () async {
      final answer = await boot(
        _Countries(
          open: <String>['NG'],
          signedIn: true,
          own: 'RW',
          ownStays: true,
        ),
        'RW',
      );
      expect(answer.countryPack.countryCode, 'RW');
      expect(answer.countryPack.status, CountryStatus.disabled);
      expect(answer.closedCountry, isNull);
      expect(answer.openCountries, <String>['NG']);
    });

    test('and with nothing open anywhere there is nothing to show', () async {
      await expectLater(
        boot(_Countries(open: const <String>[]), 'GH'),
        throwsA(
          isA<AppError>().having(
            (AppError e) => e.code,
            'code',
            ErrorCodes.countryDisabled,
          ),
        ),
      );
    });
  });
}
