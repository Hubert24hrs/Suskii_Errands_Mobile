import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:test/test.dart';

/// `offers` and `get_provider_card` as the server answers them.
class _Gateway implements SupabaseGateway {
  bool verified = true;
  bool offline = false;
  int cardReads = 0;

  @override
  Stream<List<Map<String, dynamic>>> streamRows(
    String table, {
    String columns = '*',
    String? filterColumn,
    Object? filterValue,
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) => Stream<List<Map<String, dynamic>>>.value(<Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'offer-1',
      'request_id': filterValue,
      'provider_id': 'provider-1',
      'amount_minor': 250000,
      'currency': 'NGN',
      'status': 'pending',
      'round': 1,
      'created_at': '2026-12-31T10:00:00Z',
    },
  ]);

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'get_provider_card');
    expect(args, <String, Object?>{'p_provider_id': 'provider-1'});
    cardReads++;
    if (offline) throw const AppError(ErrorCodes.network);
    return <Map<String, dynamic>>[
      <String, dynamic>{
        'display_name': 'Musa',
        'trust_level': 'new',
        'verified': verified,
      },
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Gateway gateway;
  late SupabaseOfferRepository offers;
  var now = DateTime.utc(2026, 12, 31, 10);

  setUp(() {
    gateway = _Gateway();
    offers = SupabaseOfferRepository(gateway);
    now = DateTime.utc(2026, 12, 31, 10);
  });

  Future<bool> badge() => withClock(Clock(() => now), () async {
    return (await offers.watchOffers('req-1').first).single.providerVerified;
  });

  test(
    'the badge goes a few minutes after an approval was taken back',
    () async {
      expect(await badge(), isTrue);
      gateway.verified = false;
      // The list is read every ten seconds, the card is not.
      now = now.add(const Duration(seconds: 50));
      expect(await badge(), isTrue);
      expect(gateway.cardReads, 1);
      now = now.add(const Duration(minutes: 2));
      expect(await badge(), isFalse);
      expect(gateway.cardReads, 2);
    },
  );

  test(
    'a card that cannot be read again does not take the offers away',
    () async {
      expect(await badge(), isTrue);
      gateway.offline = true;
      now = now.add(const Duration(minutes: 3));
      expect(await badge(), isTrue);
      // It is asked for again the next time, not two minutes later.
      gateway
        ..offline = false
        ..verified = false;
      now = now.add(const Duration(seconds: 10));
      expect(await badge(), isFalse);
    },
  );

  test('without any card the failure is told', () async {
    gateway.offline = true;
    await expectLater(
      badge(),
      throwsA(
        isA<AppError>().having((e) => e.code, 'code', ErrorCodes.network),
      ),
    );
  });
}
