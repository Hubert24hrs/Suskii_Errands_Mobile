import 'dart:async';
import 'dart:math';

import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// `offers` as PostgREST serves them, with [pings] standing in for the timer.
class _Gateway implements SupabaseGateway {
  final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
  final StreamController<void> pings = StreamController<void>.broadcast();
  Duration? every;

  @override
  String? get currentAuthUserId => 'provider-1';

  @override
  Stream<T> streamRead<T>(
    Future<T> Function() read, {
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
  }) {
    this.every = every;
    StreamSubscription<void>? pinged;
    late final StreamController<T> controller;
    Future<void> again() async => controller.add(await read());
    controller = StreamController<T>(
      onListen: () {
        unawaited(again());
        pinged = pings.stream.listen((_) => unawaited(again()));
      },
      onCancel: () => pinged?.cancel(),
    );
    return controller.stream;
  }

  /// Newest first and cut to [limit], as the server answers.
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
    expect((table, column, value), ('offers', 'provider_id', 'provider-1'));
    final read = List<Map<String, dynamic>>.of(rows);
    if (orderBy != null) {
      read.sort((a, b) {
        final order = '${a[orderBy]}'.compareTo('${b[orderBy]}');
        return ascending ? order : -order;
      });
    }
    // The server's own cut (`max_rows`), whatever is asked for.
    return read.take(min(limit ?? 1000, 1000)).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, dynamic> _row(
  String id,
  String side,
  String status,
  int minor,
  int round,
) => <String, dynamic>{
  'id': id,
  'thread_id': 'thread-1',
  'request_id': 'req-1',
  'provider_id': 'provider-1',
  'author_side': side,
  'amount_minor': minor,
  'currency': 'NGN',
  'message': null,
  'status': status,
  'round': round,
  'expires_at': '2026-12-22T10:30:00Z',
  'created_at': '2026-12-22T10:0$round:00Z',
};

void main() {
  test("the customer's counter reaches a list that is already open", () async {
    final gateway = _Gateway()
      ..rows.add(_row('o1', 'provider', 'pending', 250000, 1));
    final seen = <List<Offer>>[];
    final watching = SupabaseProviderRepository(gateway)
        .watchMyOffers()
        .listen(seen.add);
    await pumpEventQueue();
    expect(
      currentOffers(seen.last).single.isOwnPendingFor(UserMode.provider),
      isTrue,
    );

    gateway.rows
      ..clear()
      ..addAll(<Map<String, dynamic>>[
        _row('o1', 'provider', 'countered', 250000, 1),
        _row('o2', 'customer', 'pending', 220000, 2),
      ]);
    gateway.pings.add(null);
    await pumpEventQueue();

    expect(seen.last.map((o) => o.id), <String>['o2', 'o1']);
    final live = currentOffers(seen.last).single;
    expect(live.amount, const Money(220000, 'NGN'));
    expect(live.awaitsAnswerFrom(UserMode.provider), isTrue);
    // A counter stays open for minutes, so the list may not lag by many.
    expect(gateway.every, lessThanOrEqualTo(const Duration(seconds: 15)));
    await watching.cancel();
  });

  test('the newest offer is there, however many came before it', () async {
    final gateway = _Gateway()
      ..rows.addAll(<Map<String, dynamic>>[
        for (var i = 0; i < 1200; i++)
          _row('old-$i', 'provider', 'expired', 250000, 1),
        _row('new', 'customer', 'pending', 220000, 2),
      ]);
    final offers = await SupabaseProviderRepository(gateway)
        .watchMyOffers()
        .first;
    expect(offers.first.id, 'new');
    // Read every few seconds while the page is open: not all of them.
    expect(offers.length, lessThan(500));
  });
}
