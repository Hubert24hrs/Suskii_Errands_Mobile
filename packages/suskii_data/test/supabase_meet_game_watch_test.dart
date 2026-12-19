import 'dart:async';

import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// `meet_get_round` answers with [current], except on the reads numbered in
/// [failing]; [pings] stands in for a broadcast on a joined topic.
class _Gateway implements SupabaseGateway {
  _Gateway(this.current);

  Map<String, Object?> current;
  int reads = 0;
  final Set<int> failing = <int>{};
  final List<List<String>> joined = <List<String>>[];
  final StreamController<void> pings = StreamController<void>.broadcast();
  bool left = false;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'meet_get_round');
    expect(args['p_round_id'], 'r1');
    reads++;
    if (failing.contains(reads)) throw StateError('network');
    return current;
  }

  // Like the real one: a tick at once, then one per broadcast.
  @override
  Stream<void> refreshes({
    List<String> topics = const <String>[],
    Duration every = const Duration(seconds: 15),
    Stream<void>? nudges,
  }) {
    joined.add(topics);
    StreamSubscription<void>? sub;
    late final StreamController<void> controller;
    controller = StreamController<void>(
      onListen: () {
        controller.add(null);
        sub = pings.stream.listen(controller.add);
      },
      onCancel: () async {
        left = true;
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _round(
  String state, {
  bool answered = false,
  bool peerAnswered = false,
}) => <String, Object?>{
  'round_id': 'r1',
  'conversation_id': 'c1',
  'game_key': 'this_or_that',
  'prompt': 'Jollof rice or fried rice?',
  'options': <String>['Jollof rice', 'Fried rice'],
  'state': state,
  'my_answer': answered
      ? <String, Object?>{'from_me': true, 'choice': 0, 'label': 'Jollof rice'}
      : null,
  'peer_answered': peerAnswered,
  'answers': state == 'revealed'
      ? <Map<String, Object?>>[
          <String, Object?>{
            'from_me': true,
            'choice': 0,
            'label': 'Jollof rice',
          },
          <String, Object?>{
            'from_me': false,
            'choice': 0,
            'label': 'Jollof rice',
          },
        ]
      : null,
};

/// An open round screen follows the round through `meet:<conversation>`,
/// where `meet_answer_game` broadcasts `meet.game` for every answer.
void main() {
  test(
    're-reads on the conversation topic until the reveal, then leaves it',
    () async {
      final gateway = _Gateway(_round('waiting', answered: true));
      final repo = SupabaseMeetGameRepository(gateway);
      final seen = <GameRound>[];
      final done = Completer<void>();
      repo.watchRound('r1').listen(seen.add, onDone: done.complete);
      await pumpEventQueue();
      expect(seen.map((r) => r.state), <GameRoundState>[
        GameRoundState.waiting,
      ]);
      expect(gateway.joined, <List<String>>[
        <String>['meet:c1'],
      ]);

      gateway.current = _round('waiting', answered: true, peerAnswered: true);
      gateway.pings.add(null);
      await pumpEventQueue();
      expect(seen.last.peerAnswered, isTrue);

      gateway.current = _round('revealed', answered: true, peerAnswered: true);
      gateway.pings.add(null);
      await done.future;
      expect(seen.last.state, GameRoundState.revealed);
      expect(seen.last.sameChoice, isTrue);
      expect(gateway.left, isTrue);
    },
  );

  test(
    'a failed re-read keeps the round on screen; the next one reveals',
    () async {
      final gateway = _Gateway(_round('waiting', answered: true))
        // Read 1 is the round itself; read 2, the re-read on joining, fails.
        ..failing.add(2);
      final seen = <GameRound>[];
      final errors = <Object>[];
      final done = Completer<void>();
      SupabaseMeetGameRepository(gateway)
          .watchRound('r1')
          .listen(seen.add, onError: errors.add, onDone: done.complete);
      await pumpEventQueue();
      expect(gateway.reads, 2);
      expect(seen.map((r) => r.state), <GameRoundState>[
        GameRoundState.waiting,
      ]);
      expect(errors, isEmpty);

      gateway.current = _round('revealed', answered: true, peerAnswered: true);
      gateway.pings.add(null);
      await done.future;
      expect(seen.last.state, GameRoundState.revealed);
      expect(errors, isEmpty);
    },
  );

  test(
    'closing the screen while the round waits stops the re-reads at once',
    () async {
      final gateway = _Gateway(_round('waiting', answered: true));
      final sub = SupabaseMeetGameRepository(gateway)
          .watchRound('r1')
          .listen((_) {});
      await pumpEventQueue();
      expect(gateway.joined, hasLength(1));
      final reads = gateway.reads;

      // Not awaited yet: a cancel that does not reach the re-reads never
      // completes while the round stays the same.
      final cancelled = sub.cancel();
      await pumpEventQueue();
      expect(gateway.left, isTrue);
      gateway.pings.add(null);
      await pumpEventQueue();
      expect(gateway.reads, reads);
      await cancelled;
    },
  );

  test('a round that cannot be read at all is an error', () async {
    final gateway = _Gateway(_round('waiting'))..failing.add(1);
    await expectLater(
      SupabaseMeetGameRepository(gateway).watchRound('r1'),
      emitsError(isA<StateError>()),
    );
    expect(gateway.joined, isEmpty);
  });

  test(
    'a round that is no longer waiting is read once and joins nothing',
    () async {
      final gateway = _Gateway(_round('expired'));
      final rounds = await SupabaseMeetGameRepository(gateway)
          .watchRound('r1')
          .toList();
      expect(rounds.single.state, GameRoundState.expired);
      expect(gateway.joined, isEmpty);
      expect(gateway.reads, 1);
    },
  );
}
