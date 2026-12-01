@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The Meet entities parse the authored contract fixtures as they are
/// (`contracts/v1/fixtures/meet`), so the apps and the server agree on one
/// shape.
Map<String, dynamic> _fixture(String name) => jsonDecode(
  File('../../contracts/v1/fixtures/meet/$name').readAsStringSync(),
) as Map<String, dynamic>;

void main() {
  test('daily-set.json parses into full cards', () {
    final fixture = _fixture('daily-set.json');
    final cards = <DiscoveryCard>[
      for (final row in fixture['meet_daily_set'] as List<dynamic>)
        DiscoveryCard.fromJson(row as Map<String, dynamic>),
    ];
    expect(cards, hasLength(3));
    final ada = cards.first;
    expect(ada.firstName, 'Ada');
    expect(ada.distanceBand, DistanceBand.under5);
    expect(ada.active, ActivityBand.today);
    expect(ada.photos.first.path, contains('/p/'));
    expect(ada.dailyAnswer?.answer, 'Beach, every time');
    expect(ada.hasTag(MeetCardTag.newHere), isTrue);
    expect(cards[1].superInterestFromThem, isTrue);
    expect(cards[1].distanceBand, DistanceBand.tenToTwentyFive);
    expect(cards[2].intent, MeetIntent.open);
    expect(cards[2].distanceBand, DistanceBand.over50);
  });

  test('expiring-match.json parses swipe results and matches', () {
    final fixture = _fixture('expiring-match.json');
    final swipe = SwipeResult.fromJson(
      (fixture['meet_swipe_mutual_like'] as Map<String, dynamic>)['response']
          as Map<String, dynamic>,
    );
    expect(swipe.matched, isTrue);
    expect(swipe.conversationId, isNotNull);
    final matches = <MeetMatch>[
      for (final row in fixture['meet_matches'] as List<dynamic>)
        MeetMatch.fromJson(row as Map<String, dynamic>),
    ];
    expect(matches.first.counting, isTrue);
    expect(matches.first.profile.photo?.thumbPath, contains('/pt/'));
    expect(matches.last.status, MeetMatchStatus.active);
    expect(matches.last.engaged, isTrue);
  });

  test('meet_get_state with Meet off is the legacy page', () {
    final state = MeetState.fromJson(<String, dynamic>{
      'v5': false,
      'features': <dynamic>[],
      'eligibility': null,
      'guidelines': null,
      'profile': null,
      'restrictions': <dynamic>[],
      'suspension': null,
      'unread': null,
    });
    expect(state.v5, isFalse);
    expect(state.has(MeetFeature.discovery), isFalse);
  });

  test('a removed or unknown profile status parses instead of throwing', () {
    MeetState parse(String status) => MeetState.fromJson(<String, dynamic>{
      'v5': true,
      'features': <dynamic>['discovery'],
      'eligibility': 'eligible',
      'guidelines': null,
      'profile': <String, dynamic>{
        'id': 'p1',
        'status': status,
        'discoverable': false,
        'paused': false,
        'verified': false,
        'held': false,
      },
      'restrictions': <dynamic>[],
      'suspension': null,
      'unread': null,
    });
    expect(parse('removed').profile!.status, MeetProfileStatus.removed);
    expect(
      parse('a_status_from_the_future').profile!.status,
      MeetProfileStatus.removed,
    );
  });

  test('meet_get_state names features, restrictions and a permanent ban', () {
    final now = DateTime.utc(2026, 12, 3, 12);
    final state = MeetState.fromJson(<String, dynamic>{
      'v5': true,
      'features': <dynamic>['discovery', 'chat', 'something_new'],
      'eligibility': 'eligible',
      'guidelines': <String, dynamic>{
        'required_version': 2,
        'accepted_version': 1,
        'url': 'https://example.test/g',
      },
      'profile': <String, dynamic>{
        'id': 'p1',
        'status': 'pending_review',
        'discoverable': false,
        'paused': false,
        'verified': false,
        'held': false,
        'completeness': <dynamic>['photo', 'area'],
      },
      'restrictions': <dynamic>[
        <String, dynamic>{
          'scope': 'messages',
          'ends_at': '2026-12-04T12:00:00+00:00',
        },
        <String, dynamic>{
          'scope': 'a_scope_from_the_future',
          'ends_at': '2026-12-04T12:00:00+00:00',
        },
      ],
      'suspension': <String, dynamic>{'ends_at': null},
      'unread': <String, dynamic>{
        'chats': 2,
        'likes': 5,
        'matches': 1,
        'requests': 0,
      },
    });
    expect(state.has(MeetFeature.chat), isTrue);
    expect(state.has(MeetFeature.nearby), isFalse);
    expect(state.guidelines!.outdated, isTrue);
    expect(state.profile!.status, MeetProfileStatus.pendingReview);
    expect(
      state.restrictedUntil(MeetRestrictionScope.messages, now),
      DateTime.utc(2026, 12, 4, 12),
    );
    expect(state.restrictedUntil(MeetRestrictionScope.likes, now), isNull);
    expect(state.suspended, isTrue);
    expect(state.suspension!.endsAt, isNull);
    expect(state.unread!.likes, 5);
  });

  test('blocked-message.json: a refusal is a status with its reason', () {
    final result = MeetSendResult.fromJson(<String, dynamic>{
      'status': 'blocked',
      'message_id': null,
      'reason': 'contact',
      'restricted_until': '2026-12-04T12:00:00+00:00',
    });
    expect(result.delivered, isFalse);
    expect(result.reason, 'contact');
    expect(result.restrictedUntil, isNotNull);
  });

  test('request wire values are the server spellings', () {
    expect(DistanceBand.values.map((b) => b.wire), <String>[
      'under_5',
      '5_10',
      '10_25',
      '25_50',
      'over_50',
    ]);
    expect(LikeKind.superInterest.wire, 'super_interest');
    expect(StatusAudience.matchesAndAdmirers.wire, 'matches_and_admirers');
    expect(MeetSubjectKind.gameAnswer.wire, 'meet_game_answer');
    expect(MeetReportReason.scamOrMoneyRequest.wire, 'scam_or_money_request');
    expect(const MeetProfileDraft(clearGender: true).genderWire, '');
    expect(
      const MeetProfileDraft(gender: MeetGender.woman).genderWire,
      'woman',
    );
    expect(const GameAnswerInput.choice(1).toWire(), <String, Object>{
      'choice': 1,
    });
  });
}
