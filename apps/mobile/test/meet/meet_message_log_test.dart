import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/features/meet/chat/meet_message_log.dart';

/// The newest page of a chat is read again on every change, the older ones
/// never (finding M8): what was read must neither vanish nor come twice.
void main() {
  /// The messages [from] to [to], newest first.
  List<MeetMessage> page(int from, int to, {String body = 'Hello'}) =>
      <MeetMessage>[
        for (var i = to; i >= from; i--)
          MeetMessage(
            id: i,
            fromMe: false,
            kind: MeetMessageKind.text,
            body: body,
            createdAt: DateTime.utc(2026, 12, 20).add(Duration(minutes: i)),
          ),
      ];
  List<int> ids(MeetMessageLog log) => <int>[
    for (final m in log.messages) m.id,
  ];
  List<int> down(int from, int to) => <int>[for (var i = from; i >= to; i--) i];

  test('a chat shorter than a page is whole', () {
    final log = MeetMessageLog()..live(page(1, 4));
    expect(ids(log), down(4, 1));
    expect(log.whole, isTrue);
    log.live(page(1, 5));
    expect(ids(log), down(5, 1));

    final empty = MeetMessageLog()..live(const <MeetMessage>[]);
    expect(empty.whole, isTrue);
    expect(empty.oldestId, isNull);
  });

  test('older pages join it until the first message', () {
    final log = MeetMessageLog()..live(page(71, 120));
    expect(log.whole, isFalse);
    expect(log.oldestId, 71);
    log.older(page(21, 70), beforeId: 71);
    expect(log.whole, isFalse);
    log.older(page(1, 20), beforeId: 21);
    expect(ids(log), down(120, 1));
    expect(log.whole, isTrue);
  });

  test('new messages push nothing out of what was read', () {
    final log = MeetMessageLog()
      ..live(page(71, 120))
      ..older(page(21, 70), beforeId: 71)
      ..live(page(81, 130));
    expect(ids(log), down(130, 21));
  });

  test('the newest page has the last word on its own messages', () {
    final log = MeetMessageLog()
      ..live(page(71, 120))
      ..older(page(21, 70), beforeId: 71)
      ..live(page(71, 120, body: 'Changed'));
    expect(log.messages.first.body, 'Changed');
    expect(log.messages.last.body, 'Hello');
    expect(ids(log), down(120, 21));
  });

  test('more new messages than a page holds: it starts again, whole pages '
      'and no hole', () {
    final log = MeetMessageLog()
      ..live(page(71, 120))
      ..older(page(21, 70), beforeId: 71)
      ..live(page(131, 180));
    expect(ids(log), down(180, 131));
    expect(log.whole, isFalse);
    // The answer to what was asked before that comes too late to be used.
    log.older(page(1, 20), beforeId: 21);
    expect(ids(log), down(180, 131));
    log.older(page(81, 130), beforeId: 131);
    expect(ids(log), down(180, 81));
  });

  test('a message that changed here is drawn as it is now', () {
    final log = MeetMessageLog()
      ..live(page(71, 120))
      ..older(page(21, 70), beforeId: 71);
    final old = log.messages.last;
    log.replace(
      old.copyWith(
        reactions: const <MeetReaction>[
          MeetReaction(emoji: '👍', fromMe: true),
        ],
      ),
    );
    expect(log.messages.last.reactions, hasLength(1));
    expect(ids(log), down(120, 21));
  });
}
