import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'harness.dart';

/// Ada as somebody Meet is open to who has never joined it.
void neverJoinedMeet(MockMeetDatabase meet) => meet
  ..v5 = true
  ..eligibility.remove('user-ada')
  ..acceptedGuidelines.remove('user-ada')
  ..profileOf.remove('user-ada');

/// Picks a year where Meet asks for the date of birth, which gives
/// 1 December of it: the one that makes somebody [age] on whatever day this
/// runs. Returns the date.
Future<DateTime> pickMeetAge(WidgetTester tester, int age) async {
  final now = DateTime.now();
  final date = DateTime(
    now.year - age - (now.month == DateTime.december ? 0 : 1),
    DateTime.december,
  );
  await tester.tap(find.byKey(const ValueKey<String>('meet.gate.dob')));
  await settle(tester);
  final year = find.text('${date.year}');
  await tester.ensureVisible(year.last);
  await tester.tap(year.last);
  await settle(tester);
  await tester.tap(find.text('OK'));
  await settle(tester);
  return date;
}

/// [n] more members of the Meet mock near Ada, "Person 1" the first. Their
/// profiles are `meet-p-x1` and on.
List<MockMeetPerson> addMeetPeople(MockMeetDatabase meet, int n) {
  const drawing = 'illustration:1.1.0.1.0.0.0';
  final people = <MockMeetPerson>[
    for (var i = 1; i <= n; i++)
      MockMeetPerson(
        profileId: 'meet-p-x$i',
        userId: 'meet-user-x$i',
        firstName: 'Person $i',
        age: 25,
        intent: MeetIntent.friendship,
        interests: const <String>['travel'],
        band: DistanceBand.under5,
        areaLabel: 'Lekki, Lagos',
        active: ActivityBand.today,
        verified: false,
        newHere: false,
        bio: null,
        photos: <MeetOwnPhoto>[
          MeetOwnPhoto(
            id: 'meet-p-x$i-ph-1',
            position: 0,
            status: MeetPhotoStatus.approved,
            mediaPath: drawing,
            thumbPath: drawing,
          ),
        ],
        prompts: const <MeetOwnPrompt>[],
      ),
  ];
  for (final p in people) {
    meet.people[p.profileId] = p;
    meet.profileOf[p.userId] = p.profileId;
  }
  return people;
}

/// [n] more of Ada's chats, older than the seeded ones and each a day older
/// than the one before: `meet-c-x1`, with Person 1, is the newest of them.
void addMeetChats(MockMeetDatabase meet, int n) {
  assert(n < 100, 'the messages take the ids under the seeded ones');
  const ada = 'meet-p-ada';
  final now = clock.now().toUtc();
  for (final (i, person) in addMeetPeople(meet, n).indexed) {
    final at = now.subtract(Duration(days: i + 2));
    final chat = MockMeetConversation(
      id: 'meet-c-x${i + 1}',
      a: ada,
      b: person.profileId,
      matchId: 'meet-m-x${i + 1}',
      openedAt: at,
    );
    chat.messages.add(
      MockMeetMessage(
        id: 100 - i,
        sender: person.profileId,
        kind: MeetMessageKind.text,
        body: 'Hello from Person ${i + 1}',
        at: at,
      ),
    );
    chat.lastRead[ada] = 100 - i;
    meet.conversations[chat.id] = chat;
    meet.matches[chat.matchId!] = MockMeetMatch(
      id: chat.matchId!,
      a: ada,
      b: person.profileId,
      status: MeetMatchStatus.active,
      matchedAt: at,
      expiresAt: at,
      conversationId: chat.id,
    );
  }
}

/// Fills [chat] with [n] messages a minute apart, "Line 1" the first, taking
/// turns between its two members. Their ids are 1001 and on.
void fillMeetChat(MockMeetConversation chat, int n) {
  final now = clock.now().toUtc();
  chat.messages
    ..clear()
    ..addAll(<MockMeetMessage>[
      for (var i = 1; i <= n; i++)
        MockMeetMessage(
          id: 1000 + i,
          sender: i.isEven ? chat.a : chat.b,
          kind: MeetMessageKind.text,
          body: 'Line $i',
          at: now.subtract(Duration(minutes: n - i)),
        ),
    ]);
}
