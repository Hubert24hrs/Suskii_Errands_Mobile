import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The functions called, and one answer for each.
class _Gateway implements SupabaseGateway {
  _Gateway(this.answer);

  final Object answer;
  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    calls.add((function, args));
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'report_meetup: the reason by its code, and the block it answers',
    () async {
      final gateway = _Gateway(<String, dynamic>{
        'report_id': 'r1',
        'blocked': true,
      });
      final receipt = await SupabaseMeetupRepository(gateway).reportMeetup(
        'm1',
        reason: MeetReportReason.askingForGifts,
        details: 'Asked for a deposit.',
        idempotencyKey: 'k1',
      );
      expect(receipt.reportId, 'r1');
      expect(receipt.blocked, isTrue);
      final (function, args) = gateway.calls.single;
      expect(function, 'report_meetup');
      expect(args, <String, Object?>{
        'p_idempotency_key': 'k1',
        'p_meetup_id': 'm1',
        'p_reason_code': 'asking_for_gifts',
        'p_details': 'Asked for a deposit.',
        'p_block': true,
      });
    },
  );

  test('blocked is what the server says, not what was asked', () async {
    final gateway = _Gateway(<String, dynamic>{
      'report_id': 'r1',
      'blocked': false,
    });
    final receipt = await SupabaseMeetupRepository(
      gateway,
    ).reportMeetup('m1', reason: MeetReportReason.spam, idempotencyKey: 'k1');
    expect(receipt.blocked, isFalse);
  });

  test(
    'a meet-up staff took down reads without a host or description',
    () async {
      final gateway = _Gateway(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'm1',
          'title': 'Rooftop party',
          'description': null,
          'topic': 'social',
          'venue_name': 'Freedom Park',
          'venue_lat': 6.44,
          'venue_lng': 3.39,
          'starts_at': '2026-12-24T10:00:00Z',
          'ends_at': '2026-12-24T12:00:00Z',
          'capacity': 10,
          'attendee_count': 2,
          'status': 'cancelled',
          'host_first_name': null,
          'is_host': false,
          'is_attending': true,
          'distance_km': null,
        },
      ]);
      final meetup = await SupabaseMeetupRepository(gateway).getMeetup('m1');
      expect(meetup.isCancelled, isTrue);
      expect(meetup.hostFirstName, isEmpty);
      expect(meetup.description, isEmpty);
    },
  );
}
