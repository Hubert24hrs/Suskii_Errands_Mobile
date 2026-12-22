import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

Matcher _code(String code) =>
    isA<AppError>().having((AppError e) => e.code, 'code', code);

void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockMeetupRepository repo;

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero, currentUserId: 'user-kofi');
    repo = MockMeetupRepository(db, behavior);
  });

  MeetupDraft draft({Duration startIn = const Duration(days: 1)}) {
    final start = clock.now().add(startIn);
    return MeetupDraft(
      title: 'Sunday picnic',
      description: 'Bring something to share.',
      topic: MeetupTopic.foodDrink,
      venueName: 'Muri Okunola Park',
      venue: const GeoPoint(latitude: 6.43, longitude: 3.42),
      startsAt: start,
      endsAt: start.add(const Duration(hours: 3)),
      capacity: 2,
    );
  }

  test(
    'lists upcoming meet-ups soonest first, with distance near a point',
    () async {
      final list = await repo.listMeetups(
        near: const GeoPoint(latitude: 6.45, longitude: 3.40),
      );
      expect(list, isNotEmpty);
      expect(list.first.startsAt.isBefore(list.last.startsAt), isTrue);
      expect(list.every((Meetup m) => m.distanceKm != null), isTrue);
      expect(list.first.hostFirstName, isNot(contains(' ')));
    },
  );

  test('a host creates one; others join until it is full', () async {
    final d = draft();
    final id = await repo.createMeetup(d, idempotencyKey: 'k-create');
    expect(await repo.createMeetup(d, idempotencyKey: 'k-create'), id);
    expect((await repo.getMeetup(id)).isHost, isTrue);

    behavior.currentUserId = 'user-ada';
    expect(await repo.joinMeetup(id, idempotencyKey: 'k-j1'), 1);
    behavior.currentUserId = 'user-chidi';
    expect(await repo.joinMeetup(id, idempotencyKey: 'k-j2'), 2);
    expect(
      (await repo.attendees(id)).map((MeetupAttendee a) => a.firstName),
      <String>['Kofi', 'Adaeze', 'Chidi'],
    );
    behavior.currentUserId = 'user-bola';
    await expectLater(
      repo.joinMeetup(id, idempotencyKey: 'k-j3'),
      throwsA(_code(ErrorCodes.meetupFull)),
    );
    await expectLater(
      repo.attendees(id),
      throwsA(_code(ErrorCodes.meetupNotFound)),
    );
  });

  test('time rules and the host limit', () async {
    await expectLater(
      repo.createMeetup(
        draft(startIn: const Duration(minutes: 5)),
        idempotencyKey: 'k-soon',
      ),
      throwsA(_code(ErrorCodes.meetupTimeInvalid)),
    );
    for (var i = 0; i < 3; i++) {
      await repo.createMeetup(
        draft(startIn: Duration(days: i + 1)),
        idempotencyKey: 'k-$i',
      );
    }
    await expectLater(
      repo.createMeetup(
        draft(startIn: const Duration(days: 9)),
        idempotencyKey: 'k-4',
      ),
      throwsA(_code(ErrorCodes.meetupLimitReached)),
    );
  });

  test('cancelling takes it off the list; only the host can', () async {
    final id = await repo.createMeetup(draft(), idempotencyKey: 'k-c');
    behavior.currentUserId = 'user-ada';
    await expectLater(
      repo.cancelMeetup(id, idempotencyKey: 'k-x'),
      throwsA(_code(ErrorCodes.meetupNotFound)),
    );
    behavior.currentUserId = 'user-kofi';
    await repo.cancelMeetup(id, idempotencyKey: 'k-x2');
    expect((await repo.listMeetups()).any((Meetup m) => m.id == id), isFalse);
    expect((await repo.myMeetups()).single.isCancelled, isTrue);
  });

  group('reporting (M2)', () {
    test('blocks the host: their meet-ups and your places go', () async {
      // Chidi hosts meet-1 and meet-3; Kofi is going to both.
      await repo.joinMeetup('meet-1', idempotencyKey: 'k-j1');
      await repo.joinMeetup('meet-3', idempotencyKey: 'k-j3');
      Future<MeetReportReceipt> report() => repo.reportMeetup(
        'meet-1',
        reason: MeetReportReason.scamOrMoneyRequest,
        details: ' Asked for a deposit. ',
        idempotencyKey: 'k-r1',
      );
      final receipt = await report();
      expect(receipt.blocked, isTrue);
      expect(db.meetupReports.single.details, 'Asked for a deposit.');
      expect(await repo.myMeetups(), isEmpty);
      expect((await repo.listMeetups()).map((Meetup m) => m.id), <String>[
        'meet-2',
      ]);
      await expectLater(
        repo.getMeetup('meet-1'),
        throwsA(_code(ErrorCodes.meetupNotFound)),
      );
      // A lost answer is still there to be had, although the meet-up is gone.
      expect((await report()).reportId, receipt.reportId);
      expect(db.meetupReports, hasLength(1));
      // The host does not see the person who blocked them either.
      behavior.currentUserId = 'user-kofi';
      final mine = await repo.createMeetup(draft(), idempotencyKey: 'k-c');
      behavior.currentUserId = 'user-chidi';
      expect(
        (await repo.listMeetups()).map((Meetup m) => m.id),
        isNot(contains(mine)),
      );
    });

    test('without a block nothing leaves the lists', () async {
      await repo.joinMeetup('meet-1', idempotencyKey: 'k-j1');
      final receipt = await repo.reportMeetup(
        'meet-1',
        reason: MeetReportReason.spam,
        block: false,
        idempotencyKey: 'k-r1',
      );
      expect(receipt.blocked, isFalse);
      expect((await repo.myMeetups()).single.id, 'meet-1');
    });

    test('not your own, and at most 20 a day', () async {
      behavior.currentUserId = 'user-chidi';
      await expectLater(
        repo.reportMeetup(
          'meet-1',
          reason: MeetReportReason.spam,
          idempotencyKey: 'k-own',
        ),
        throwsA(_code(ErrorCodes.invalidArgument)),
      );
      behavior.currentUserId = 'user-kofi';
      for (var i = 0; i < 20; i++) {
        await repo.reportMeetup(
          'meet-1',
          reason: MeetReportReason.spam,
          block: false,
          idempotencyKey: 'k-r$i',
        );
      }
      await expectLater(
        repo.reportMeetup(
          'meet-1',
          reason: MeetReportReason.spam,
          idempotencyKey: 'k-r21',
        ),
        throwsA(_code(ErrorCodes.rateLimited)),
      );
    });
  });

  group('once Meet is open for the account', () {
    // Kofi as somebody who has never joined it.
    setUp(
      () => db.meet
        ..v5 = true
        ..eligibility.remove('user-kofi')
        ..profileOf.remove('user-kofi'),
    );

    Future<int> join(String key) =>
        repo.joinMeetup('meet-1', idempotencyKey: key);

    test(
      'hosting and joining ask for a date of birth, looking does not',
      () async {
        expect(await repo.listMeetups(), isNotEmpty);
        expect((await repo.getMeetup('meet-1')).title, isNotEmpty);
        final d = draft();
        final missing = throwsA(_code(ErrorCodes.meetEligibilityRequired));
        await expectLater(repo.createMeetup(d, idempotencyKey: 'k-c'), missing);
        await expectLater(join('k-j'), missing);

        await MockMeetAccessRepository(db, behavior).checkIn(
          birthDate: DateTime(clock.now().year - 25),
          guidelinesVersion: db.meet.guidelinesVersion,
          idempotencyKey: 'k-age',
        );
        // Asked before the key was used, so the same one is still good.
        expect(await repo.createMeetup(d, idempotencyKey: 'k-c'), isNotEmpty);
        expect(await join('k-j'), greaterThan(0));
      },
    );

    test('an account Meet refused keeps only its own meet-ups', () async {
      await expectLater(
        MockMeetAccessRepository(db, behavior).checkIn(
          birthDate: DateTime(clock.now().year - 15),
          guidelinesVersion: db.meet.guidelinesVersion,
          idempotencyKey: 'k-age',
        ),
        completion(
          isA<MeetCheckInResult>().having(
            (r) => r.status,
            'status',
            MeetCheckInStatus.refused,
          ),
        ),
      );
      db.meetupAttendees['meet-3']!['user-kofi'] = clock.now();
      final refused = throwsA(_code(ErrorCodes.meetUnavailable));
      await expectLater(join('k-j'), refused);
      await expectLater(
        repo.createMeetup(draft(), idempotencyKey: 'k-c'),
        refused,
      );
      await expectLater(repo.listMeetups(), refused);
      await expectLater(
        repo.getMeetup('meet-1'),
        throwsA(_code(ErrorCodes.meetupNotFound)),
      );
      expect((await repo.getMeetup('meet-3')).isAttending, isTrue);

      // After 30 days the date may be tried again, here as at the door.
      db.meet.refusedAt['user-kofi'] = clock.now().subtract(
        const Duration(days: 30),
      );
      await expectLater(
        join('k-j2'),
        throwsA(_code(ErrorCodes.meetEligibilityRequired)),
      );
    });

    test('a paused account is told that, not asked for a date', () async {
      db.meet.suspensions['user-kofi'] = null;
      await expectLater(join('k-j'), throwsA(_code(ErrorCodes.meetSuspended)));
    });
  });

  test(
    'one staff took down is cancelled to those going, gone to others (M3)',
    () async {
      await repo.joinMeetup('meet-1', idempotencyKey: 'k-j1');
      db.meetupsTakenDown.add('meet-1');
      final seen = await repo.getMeetup('meet-1');
      expect(seen.isCancelled, isTrue);
      expect(seen.description, isEmpty);
      expect(seen.hostFirstName, isEmpty);
      expect(
        (await repo.attendees('meet-1')).map((MeetupAttendee a) => a.isHost),
        <bool>[false],
      );
      for (final other in <String>['user-ada', 'user-chidi']) {
        behavior.currentUserId = other;
        await expectLater(
          repo.getMeetup('meet-1'),
          throwsA(_code(ErrorCodes.meetupNotFound)),
        );
      }
    },
  );
}
