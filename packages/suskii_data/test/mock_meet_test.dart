import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

Matcher _code(String code) =>
    isA<AppError>().having((AppError e) => e.code, 'code', code);

/// The Meet mocks mirror the server's rules (design §6.6): the same codes,
/// limits and timers, refusals returned rather than raised, replays.
void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockMeetAccessRepository access;
  late MockMeetProfileRepository profile;
  late MockMeetDiscoveryRepository discovery;
  late MockMeetMatchRepository matches;
  late MockMeetChatRepository chat;
  late MockMeetStatusRepository statuses;
  late MockMeetGameRepository games;
  late MockMeetSafetyRepository safety;
  var n = 0;
  String key() => 'key-${++n}';

  setUp(() {
    // Meet v5 is off in the mock by default, as it is for non-testers.
    db = MockDatabase()..meet.v5 = true;
    behavior = MockBehavior(latency: Duration.zero);
    access = MockMeetAccessRepository(db, behavior);
    profile = MockMeetProfileRepository(db, behavior);
    discovery = MockMeetDiscoveryRepository(db, behavior);
    matches = MockMeetMatchRepository(db, behavior);
    chat = MockMeetChatRepository(db, behavior);
    statuses = MockMeetStatusRepository(db, behavior);
    games = MockMeetGameRepository(db, behavior);
    safety = MockMeetSafetyRepository(db, behavior);
  });

  group('access', () {
    test('Ada lands on Discover: eligible, active, every M1 feature', () async {
      final state = await access.getState();
      expect(state.v5, isTrue);
      expect(state.eligibility, MeetEligibility.eligible);
      expect(state.guidelines!.outdated, isFalse);
      expect(state.profile!.status, MeetProfileStatus.active);
      expect(state.has(MeetFeature.discovery), isTrue);
      expect(state.unread!.matches, 1);
      expect(state.unread!.likes, greaterThan(0));
    });

    test('a fresh mock has Meet v5 off, like 1.4.0', () async {
      final fresh = MockDatabase();
      expect(fresh.meet.v5, isFalse);
      expect(
        (await MockMeetAccessRepository(fresh, behavior).getState()).v5,
        isFalse,
      );
    });

    test('Meet off answers v5 false and every call is unavailable', () async {
      db.meet.v5 = false;
      expect((await access.getState()).v5, isFalse);
      await expectLater(
        discovery.dailySet(),
        throwsA(_code(ErrorCodes.featureUnavailable)),
      );
    });

    // Owner, 2026-12-22: gently not yet, for 30 days, instead of never.
    test(
      'an under-18 date is refused for 30 days, then may be tried again',
      () async {
        behavior.currentUserId = 'user-bola';
        final start = DateTime(2026, 12, 22, 12);
        Future<T> after<T>(Duration time, Future<T> Function() run) =>
            withClock(Clock.fixed(start.add(time)), run);
        Future<MeetCheckInResult> checkIn(int age) => access.checkIn(
          birthDate: DateTime(clock.now().year - age),
          guidelinesVersion: 1,
          idempotencyKey: key(),
        );
        Future<MeetEligibility?> eligibility() async =>
            (await access.getState()).eligibility;

        final result = await after(Duration.zero, () => checkIn(16));
        expect(result.status, MeetCheckInStatus.refused);
        expect(result.age, isNull);

        // Another date inside the 30 days gets the same answer, and does not
        // start them again.
        const later = Duration(days: 29);
        expect(await after(later, eligibility), MeetEligibility.refused);
        expect(
          (await after(later, () => checkIn(30))).status,
          MeetCheckInStatus.refused,
        );

        const over = Duration(days: 30);
        expect(await after(over, eligibility), MeetEligibility.none);
        // Only another try is allowed: nothing in Meet opens before it passes.
        await expectLater(
          after(over, discovery.dailySet),
          throwsA(_code(ErrorCodes.meetUnavailable)),
        );
        expect(
          (await after(over, () => checkIn(30))).status,
          MeetCheckInStatus.eligible,
        );
        expect(await after(over, eligibility), MeetEligibility.eligible);
        // Somebody already in keeps the date they gave.
        await expectLater(
          after(over, () => checkIn(31)),
          throwsA(_code(ErrorCodes.meetAgeAlreadySet)),
        );
      },
    );

    test('an adult checks in once', () async {
      behavior.currentUserId = 'user-bola';
      final now = DateTime.now();
      final result = await access.checkIn(
        birthDate: DateTime(now.year - 25),
        guidelinesVersion: 1,
        idempotencyKey: key(),
      );
      expect(result.status, MeetCheckInStatus.eligible);
      expect(result.age, anyOf(24, 25));
    });
  });

  group('profile', () {
    test(
      'an area needs the location consent first, as on the server',
      () async {
        await expectLater(
          profile.setArea(lat: 6.45, lng: 3.39, idempotencyKey: key()),
          throwsA(_code(ErrorCodes.consentRequired)),
        );
        await profile.giveLocationConsent(idempotencyKey: key());
        final area = await profile.setArea(
          lat: 6.45,
          lng: 3.39,
          idempotencyKey: key(),
        );
        expect(area.areaLabel, 'Lekki, Lagos');
      },
    );

    test(
      'profile text with a phone number is refused, nothing saved',
      () async {
        await expectLater(
          profile.saveProfile(
            const MeetProfileDraft(bio: 'call me 0803 123 4567'),
            idempotencyKey: key(),
          ),
          throwsA(_code(ErrorCodes.meetContactNotAllowed)),
        );
        final mine = await profile.getMyProfile();
        expect(mine.profile!.bio, isNot(contains('0803')));
      },
    );

    test('a gender needs the sensitive-data consent the first time', () async {
      await expectLater(
        profile.saveProfile(
          const MeetProfileDraft(gender: MeetGender.woman),
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.consentRequired)),
      );
      final saved = await profile.saveProfile(
        const MeetProfileDraft(
          gender: MeetGender.woman,
          sensitiveConsent: true,
        ),
        idempotencyKey: key(),
      );
      expect(saved.gender, MeetGender.woman);
      expect(saved.showGender, isFalse);
    });

    test('photos wait for a person; the inbox objects must exist', () async {
      await expectLater(
        profile.submitPhoto(
          inboxPath: 'user-ada/missing.jpg',
          thumbInboxPath: 'user-ada/missing-t.jpg',
          position: 3,
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.uploadNotFound)),
      );
      db.uploadedObjects['user-ada/a.jpg'] = 10;
      db.uploadedObjects['user-ada/a-t.jpg'] = 5;
      final submitted = await profile.submitPhoto(
        inboxPath: 'user-ada/a.jpg',
        thumbInboxPath: 'user-ada/a-t.jpg',
        position: 3,
        idempotencyKey: key(),
      );
      expect(submitted.status, MeetPhotoStatus.processing);
      final photos = (await profile.getMyProfile()).photos;
      expect(
        photos.where((p) => p.status == MeetPhotoStatus.pendingReview),
        hasLength(2),
      );
    });

    test('an inbox upload is named the way the storage policy reads it, '
        'and that path files', () async {
      final upload = MockMediaUploadRepository(db, behavior);
      final photo = await upload.upload(
        bucket: UploadBucket.meetInbox,
        bytes: <int>[1, 2, 3],
        contentType: 'image/jpeg',
      );
      final thumb = await upload.upload(
        bucket: UploadBucket.meetInbox,
        bytes: <int>[1],
        contentType: 'image/webp',
      );
      // private.meet_upload_allowed: '^<uid>/[0-9a-f-]{36}\.(jpg|png|webp)$'
      final policy = RegExp(r'^user-ada/[0-9a-f-]{36}\.(jpg|png|webp)$');
      expect(policy.hasMatch(photo), isTrue, reason: photo);
      expect(policy.hasMatch(thumb), isTrue, reason: thumb);
      expect(photo, isNot(thumb));
      final submitted = await profile.submitPhoto(
        inboxPath: photo,
        thumbInboxPath: thumb,
        position: 3,
        idempotencyKey: key(),
      );
      expect(submitted.status, MeetPhotoStatus.processing);
    });

    test('names and types the Meet policies refuse fail before upload', () {
      final upload = MockMediaUploadRepository(db, behavior);
      expect(
        upload.upload(
          bucket: UploadBucket.meetInbox,
          bytes: <int>[1],
          contentType: 'image/jpeg',
          objectName: 'deadbeefdeadbeefdeadbeefdeadbeef',
        ),
        throwsA(_code(ErrorCodes.invalidArgument)),
      );
      expect(
        upload.upload(
          bucket: UploadBucket.meetVerify,
          bytes: <int>[1],
          contentType: 'image/png',
          objectName: '0b6f4c1e-8a4f-4d7e-9c1a-2f3b4c5d6e7f',
        ),
        throwsA(_code(ErrorCodes.invalidArgument)),
      );
    });

    test('a taken position is ERR_MEET_PHOTO_LIMIT', () async {
      db.uploadedObjects['user-ada/b.jpg'] = 10;
      db.uploadedObjects['user-ada/b-t.jpg'] = 5;
      await expectLater(
        profile.submitPhoto(
          inboxPath: 'user-ada/b.jpg',
          thumbInboxPath: 'user-ada/b-t.jpg',
          position: 0,
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetPhotoLimit)),
      );
    });
  });

  group('discovery and matches', () {
    test(
      'liking somebody who liked you matches, with a chat and a timer',
      () async {
        final set = await discovery.dailySet();
        expect(set.map((c) => c.firstName), contains('Zainab'));
        expect(set.map((c) => c.firstName), isNot(contains('Chidi')));
        final zainab = set.firstWhere((c) => c.firstName == 'Zainab');
        final k = key();
        final result = await discovery.swipe(
          profileId: zainab.profileId,
          action: SwipeAction.like,
          idempotencyKey: k,
        );
        expect(result.matched, isTrue);
        expect(result.conversationId, isNotNull);
        final left = result.expiresAt!.difference(DateTime.now().toUtc());
        expect(left.inHours, inInclusiveRange(23, 24));
        // A replay returns the same match rather than making a second one.
        final again = await discovery.swipe(
          profileId: zainab.profileId,
          action: SwipeAction.like,
          idempotencyKey: k,
        );
        expect(again.matchId, result.matchId);
        expect(
          (await discovery.dailySet()).map((c) => c.profileId),
          isNot(contains(zainab.profileId)),
        );
      },
    );

    test('a key reused for another profile is refused', () async {
      final set = await discovery.dailySet();
      final k = key();
      await discovery.swipe(
        profileId: set[0].profileId,
        action: SwipeAction.pass,
        idempotencyKey: k,
      );
      await expectLater(
        discovery.swipe(
          profileId: set[1].profileId,
          action: SwipeAction.pass,
          idempotencyKey: k,
        ),
        throwsA(_code(ErrorCodes.idempotencyKeyReused)),
      );
    });

    test('one free super interest a day', () async {
      final set = await discovery.dailySet();
      await discovery.swipe(
        profileId: set[0].profileId,
        action: SwipeAction.like,
        likeKind: LikeKind.superInterest,
        idempotencyKey: key(),
      );
      await expectLater(
        discovery.swipe(
          profileId: set[1].profileId,
          action: SwipeAction.like,
          likeKind: LikeKind.superInterest,
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetDailyLimit)),
      );
    });

    test('Nearby is bands, ordered by activity, with no repeats', () async {
      final page = await discovery.nearby();
      expect(page.cards, isNotEmpty);
      expect(page.cards.every((c) => c.distanceBand != null), isTrue);
      final bands = page.cards.map((c) => c.distanceBand!.index).toList();
      expect(bands, orderedEquals(List<int>.of(bands)..sort()));
      expect((await discovery.nearby()).cards, isEmpty);
    });

    test('likes are counted and never named; super interests are', () async {
      final summary = await discovery.likesSummary();
      expect(summary.likesCount, greaterThanOrEqualTo(4));
      expect(summary.superInterests.single.firstName, 'Tobi');
      expect(summary.winks.single.firstName, 'Amaka');
      expect((await access.getState()).unread!.likes, 0);
    });

    test('pending first; unmatch is permanent and closes the chat', () async {
      final list = await matches.matches();
      expect(list.first.status, MeetMatchStatus.pending);
      expect(list.first.profile.firstName, 'Chidi');
      await matches.unmatch(list.first.matchId, idempotencyKey: key());
      expect(
        (await matches.matches()).map((m) => m.matchId),
        isNot(contains(list.first.matchId)),
      );
      await expectLater(
        chat.sendMessage(
          conversationId: list.first.conversationId!,
          body: 'hello',
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetConversationClosed)),
      );
    });
  });

  group('chat', () {
    test('the first message engages a pending match', () async {
      final sent = await chat.sendMessage(
        conversationId: 'meet-c-1',
        body: 'Hi Chidi',
        idempotencyKey: key(),
      );
      expect(sent.delivered, isTrue);
      final m = (await matches.matches()).firstWhere(
        (m) => m.matchId == 'meet-m-1',
      );
      expect(m.status, MeetMatchStatus.active);
    });

    test('contacts are blocked, never delivered; three restrict', () async {
      final before = (await chat.messages('meet-c-2')).messages.length;
      for (var i = 0; i < 2; i++) {
        final r = await chat.sendMessage(
          conversationId: 'meet-c-2',
          body: 'my number is 0803 123 456$i',
          idempotencyKey: key(),
        );
        expect(r.status, MeetSendStatus.blocked);
        expect(r.reason, 'contact');
        expect(r.restrictedUntil, isNull);
      }
      final third = await chat.sendMessage(
        conversationId: 'meet-c-2',
        body: 'find me on ig @ada_xo',
        idempotencyKey: key(),
      );
      expect(third.status, MeetSendStatus.blocked);
      expect(third.restrictedUntil, isNotNull);
      expect((await chat.messages('meet-c-2')).messages.length, before);
      await expectLater(
        chat.sendMessage(
          conversationId: 'meet-c-2',
          body: 'sorry about that',
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetRestricted)),
      );
    });

    test('digits split across messages are joined (the tail)', () async {
      final first = await chat.sendMessage(
        conversationId: 'meet-c-2',
        body: '0803',
        idempotencyKey: key(),
      );
      expect(first.delivered, isTrue);
      final second = await chat.sendMessage(
        conversationId: 'meet-c-2',
        body: '1234567',
        idempotencyKey: key(),
      );
      expect(second.status, MeetSendStatus.blocked);
    });

    test('a platform named on its own is sent, with the tip', () async {
      final r = await chat.sendMessage(
        conversationId: 'meet-c-2',
        body: 'I do not really use WhatsApp',
        idempotencyKey: key(),
      );
      expect(r.delivered, isTrue);
      expect(r.reason, 'platform');
    });

    test('reactions are the six free emoji; read moves forward', () async {
      final page = await chat.messages('meet-c-2');
      final last = page.messages.first;
      await chat.reactToMessage(
        conversationId: 'meet-c-2',
        messageId: last.id,
        emoji: kMeetReactionEmoji[2],
        idempotencyKey: key(),
      );
      await expectLater(
        chat.reactToMessage(
          conversationId: 'meet-c-2',
          messageId: last.id,
          emoji: '\u{1F4B0}',
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.invalidArgument)),
      );
      await chat.markRead('meet-c-2', last.id);
      await chat.markRead('meet-c-2', 1);
      final list = await chat.conversations();
      expect(list.firstWhere((c) => c.conversationId == 'meet-c-2').unread, 0);
    });

    test('the message stream stays open on an empty conversation', () async {
      final first = await chat.watchMessages('meet-c-1').first;
      expect(first.messages, isEmpty);
    });
  });

  group('statuses and games', () {
    test('a match status is in the ring; posting is screened', () async {
      final ring = await statuses.ring();
      expect(ring.single.profile.firstName, 'Chidi');
      expect(ring.single.allSeen, isFalse);
      await expectLater(
        statuses.post(
          const MeetStatusDraft.text(
            body: 'dm me on ig @ada.xo',
            backgroundKey: 'g1',
          ),
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetContactNotAllowed)),
      );
      final posted = await statuses.post(
        const MeetStatusDraft.text(body: 'Jollof tonight', backgroundKey: 'g2'),
        idempotencyKey: key(),
      );
      expect(posted.state, StatusState.live);
      expect((await statuses.ring()).first.isMe, isTrue);
      await expectLater(
        statuses.post(
          const MeetStatusDraft.photo(inboxPath: 'a', thumbInboxPath: 'b'),
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.meetVerificationRequired)),
      );
    });

    test('answers reveal only once both have answered', () async {
      final round = await games.round('meet-r-1');
      expect(round.peerAnswered, isFalse);
      expect(round.answers, isNull);
      behavior.currentUserId = 'user-kofi';
      final kofi = await games.answer(
        roundId: 'meet-r-1',
        answer: const GameAnswerInput.choice(0),
        idempotencyKey: key(),
      );
      expect(kofi.state, GameRoundState.waiting);
      behavior.currentUserId = 'user-ada';
      final ada = await games.answer(
        roundId: 'meet-r-1',
        answer: const GameAnswerInput.choice(0),
        idempotencyKey: key(),
      );
      expect(ada.state, GameRoundState.revealed);
      expect(ada.answers, hasLength(2));
      expect(ada.answers!.first.fromMe, isTrue);
      expect((await games.round('meet-r-1')).sameChoice, isTrue);
    });

    test('a watched round shows the reveal when the other answers', () async {
      final seen = <GameRound>[];
      final sub = games.watchRound('meet-r-1').listen(seen.add);
      await pumpEventQueue();
      expect(seen.last.state, GameRoundState.waiting);
      await games.answer(
        roundId: 'meet-r-1',
        answer: const GameAnswerInput.choice(0),
        idempotencyKey: key(),
      );
      await pumpEventQueue();
      expect(seen.last.myAnswer?.label, 'Jollof rice');
      expect(seen.last.answers, isNull);
      // Kofi answers on his own phone: the same data, his own session.
      final kofi = MockMeetGameRepository(
        db,
        MockBehavior(latency: Duration.zero, currentUserId: 'user-kofi'),
      );
      await kofi.answer(
        roundId: 'meet-r-1',
        answer: const GameAnswerInput.choice(0),
        idempotencyKey: key(),
      );
      await pumpEventQueue();
      expect(seen.last.state, GameRoundState.revealed);
      expect(seen.last.sameChoice, isTrue);
      await sub.cancel();
    });
  });

  group('safety', () {
    test('a child-safety report holds the subject and blocks', () async {
      final receipt = await safety.report(
        subjectKind: MeetSubjectKind.profile,
        subjectId: 'meet-p-tobi',
        reason: MeetReportReason.underage,
        idempotencyKey: key(),
      );
      expect(receipt.reportId, isNotEmpty);
      expect(db.meet.people['meet-p-tobi']!.held, isTrue);
      expect(
        (await safety.blockedProfiles()).map((b) => b.profileId),
        contains('meet-p-tobi'),
      );
    });

    test('somebody who left the chat can still be reported', () async {
      expect(await safety.endedChats(), isEmpty);
      await matches.unmatch('meet-m-2', idempotencyKey: key());
      // Chidi never wrote, so there is nothing of his to report.
      await matches.unmatch('meet-m-1', idempotencyKey: key());
      final ended = (await safety.endedChats()).single;
      expect(ended.conversationId, 'meet-c-2');
      expect(ended.firstName, 'Kofi');
      expect(ended.preview, 'Haha, your turn on the game!');

      await safety.report(
        subjectKind: MeetSubjectKind.message,
        subjectId: '${ended.messageId}',
        reason: MeetReportReason.harassment,
        idempotencyKey: key(),
      );
      expect(db.meet.reports.last['subject_id'], '${ended.messageId}');
      expect(
        (await safety.blockedProfiles()).map((b) => b.profileId),
        contains(ended.profileId),
      );

      // Without a profile there is no name, and they can be reported all the
      // same.
      db.meet.people.remove(ended.profileId);
      expect((await safety.endedChats()).single.firstName, isNull);
    });

    test('a concern with no subject is child safety only', () async {
      await expectLater(
        safety.report(
          subjectKind: MeetSubjectKind.none,
          reason: MeetReportReason.spam,
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.invalidArgument)),
      );
      final receipt = await safety.report(
        subjectKind: MeetSubjectKind.none,
        reason: MeetReportReason.childSafety,
        idempotencyKey: key(),
      );
      expect(receipt.reportId, isNotEmpty);
    });

    test("that concern needs no Meet of one's own, a report about somebody "
        'does', () async {
      Future<void> report(MeetSubjectKind kind, MeetReportReason reason) =>
          safety.report(
            subjectKind: kind,
            subjectId: kind == MeetSubjectKind.none ? null : 'meet-p-tobi',
            reason: reason,
            idempotencyKey: key(),
          );
      for (final (eligibility, code) in <(MeetEligibility, String)>[
        (MeetEligibility.none, ErrorCodes.meetEligibilityRequired),
        (MeetEligibility.refused, ErrorCodes.meetUnavailable),
        (MeetEligibility.unavailable, ErrorCodes.meetUnavailable),
      ]) {
        db.meet.eligibility['user-ada'] = eligibility;
        await report(MeetSubjectKind.none, MeetReportReason.childSafety);
        await expectLater(
          report(MeetSubjectKind.profile, MeetReportReason.childSafety),
          throwsA(_code(code)),
        );
      }
      expect(db.meet.reports, hasLength(3));
      // Only where Meet is open at all.
      db.meet.v5 = false;
      await expectLater(
        report(MeetSubjectKind.none, MeetReportReason.childSafety),
        throwsA(_code(ErrorCodes.featureUnavailable)),
      );
    });

    test('blocking closes the match; unblocking never restores it', () async {
      await safety.block('meet-p-kofi', idempotencyKey: key());
      expect(
        (await matches.matches()).map((m) => m.profile.profileId),
        isNot(contains('meet-p-kofi')),
      );
      await safety.unblock('meet-p-kofi', idempotencyKey: key());
      expect(
        (await matches.matches()).map((m) => m.profile.profileId),
        isNot(contains('meet-p-kofi')),
      );
    });

    test('verification needs the consent and a selfie named for it', () async {
      await expectLater(
        safety.verificationPose(idempotencyKey: key()),
        throwsA(_code(ErrorCodes.consentRequired)),
      );
      db.meet.biometricConsent.add('user-ada');
      final pose = await safety.verificationPose(idempotencyKey: key());
      expect(pose.status, VerificationPoseStatus.issued);
      await expectLater(
        safety.submitVerification(
          verificationId: pose.verificationId,
          selfiePath: 'user-ada/other.jpg',
          idempotencyKey: key(),
        ),
        throwsA(_code(ErrorCodes.uploadNotFound)),
      );
      final upload = MockMediaUploadRepository(db, behavior);
      final path = await upload.upload(
        bucket: UploadBucket.meetVerify,
        bytes: <int>[1, 2, 3],
        contentType: 'image/jpeg',
        objectName: pose.verificationId,
      );
      expect(
        await safety.submitVerification(
          verificationId: pose.verificationId,
          selfiePath: path,
          idempotencyKey: key(),
        ),
        VerificationPoseStatus.submitted,
      );
      expect(
        (await safety.verificationPose(idempotencyKey: key())).status,
        VerificationPoseStatus.submitted,
      );
    });

    test('deleting the Meet profile keeps the birth date set', () async {
      await profile.deleteMeetProfile(idempotencyKey: key());
      final state = await access.getState();
      expect(state.profile, isNull);
      expect(state.eligibility, MeetEligibility.eligible);
      expect(await matches.matches(), isEmpty);
    });

    test('a restricted sender sees the restriction in the state', () async {
      behavior.currentUserId = 'user-emeka';
      final state = await access.getState();
      expect(
        state.restrictedUntil(
          MeetRestrictionScope.messages,
          DateTime.now().toUtc(),
        ),
        isNotNull,
      );
    });
  });
}
