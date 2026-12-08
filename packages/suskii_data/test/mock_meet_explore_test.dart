import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

Matcher _code(String code) =>
    isA<AppError>().having((AppError e) => e.code, 'code', code);

Matcher _perk(String perk) => isA<AppError>()
    .having((AppError e) => e.code, 'code', ErrorCodes.meetPerkRequired)
    .having((AppError e) => e.details, 'details', perk);

/// The Explore mock mirrors ADR-0036/ADR-0038: the perks gate what the
/// server says they gate, refusals carry the perk's name, and the boost,
/// rewind and direct-request flows keep their rules.
void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockMeetExploreRepository explore;
  late MockMeetDiscoveryRepository discovery;
  var n = 0;
  String key() => 'key-${++n}';

  void grant(String tier) {
    db.meet.heldTiers.putIfAbsent(
      behavior.currentUserId,
      () => <String, DateTime>{},
    )[tier] = clock.now().toUtc().add(
      const Duration(days: 30),
    );
  }

  setUp(() {
    db = MockDatabase()..meet.v5 = true;
    behavior = MockBehavior(latency: Duration.zero);
    explore = MockMeetExploreRepository(db, behavior);
    discovery = MockMeetDiscoveryRepository(db, behavior);
  });

  test(
    'explore: boosted people are the spotlight, never in the items',
    () async {
      final page = await explore.explore();
      expect(page.spotlight, isNotEmpty);
      final spot = {for (final c in page.spotlight) c.profileId};
      expect(page.items.where((c) => spot.contains(c.profileId)), isEmpty);
      expect(page.items.every((c) => c.km == null || c.km! >= 1), isTrue);
    },
  );

  test('the online tab only has people online', () async {
    final page = await explore.explore(tab: ExploreTab.online);
    expect(page.items.every((c) => c.online), isTrue);
  });

  test('a bad page is refused', () async {
    await expectLater(
      explore.explore(limit: 0),
      throwsA(_code(ErrorCodes.invalidArgument)),
    );
  });

  test('counts are free; who liked you needs Gold', () async {
    final counts = await explore.activityCounts();
    expect(counts.likes, greaterThan(0));
    expect(counts.canSeeLikes, isFalse);
    await expectLater(
      explore.likesReceived(),
      throwsA(_perk(MeetPerks.seeLikes)),
    );
    grant('gold');
    expect((await explore.activityCounts()).canSeeLikes, isTrue);
    expect(await explore.likesReceived(), hasLength(counts.likes));
  });

  test('visitors need Premium, and Gold includes it', () async {
    await expectLater(
      explore.profileVisitors(),
      throwsA(_perk(MeetPerks.profileVisitors)),
    );
    grant('gold');
    expect(await explore.profileVisitors(), isNotEmpty);
  });

  test('rewind brings back the last pass, once', () async {
    grant('gold');
    final set = await discovery.dailySet();
    final target = set.first.profileId;
    await discovery.swipe(
      profileId: target,
      action: SwipeAction.pass,
      idempotencyKey: key(),
    );
    final back = await explore.rewind(idempotencyKey: key());
    expect(back.profileId, target);
    expect(back.card?.profileId, target);
    await expectLater(
      explore.rewind(idempotencyKey: key()),
      throwsA(_code(ErrorCodes.meetNothingToRewind)),
    );
  });

  test('rewind without Gold names the perk', () async {
    await expectLater(
      explore.rewind(idempotencyKey: key()),
      throwsA(_perk(MeetPerks.rewind)),
    );
  });

  test('the free weekly boost: Gold, once a week', () async {
    await expectLater(
      explore.boost(idempotencyKey: key()),
      throwsA(_perk(MeetPerks.weeklyBoost)),
    );
    grant('gold');
    expect((await explore.boostStatus()).freeAvailableAt(clock.now()), isTrue);
    final k = key();
    final first = await explore.boost(idempotencyKey: k);
    // A replay is the same boost, not a second one.
    expect((await explore.boost(idempotencyKey: k)).boostId, first.boostId);
    expect((await explore.boostStatus()).activeAt(clock.now()), isTrue);
    await expectLater(
      explore.boost(idempotencyKey: key()),
      throwsA(_code(ErrorCodes.meetBoostUnavailable)),
    );
  });

  test('a chat theme needs VIP, and lapses to classic without it', () async {
    await expectLater(
      explore.setMemberPrefs(const MeetMemberPrefsPatch(chatTheme: 'ocean')),
      throwsA(_perk(MeetPerks.chatThemes)),
    );
    grant('vip');
    final prefs = await explore.setMemberPrefs(
      const MeetMemberPrefsPatch(chatTheme: 'ocean'),
    );
    expect(prefs.effectiveTheme, 'ocean');
    db.meet.heldTiers.remove(behavior.currentUserId);
    final lapsed = await explore.memberPrefs();
    expect(lapsed.chatTheme, 'ocean');
    expect(lapsed.effectiveTheme, 'classic');
  });

  test('direct requests: Premium to send, accepting opens a chat', () async {
    final someone = (await discovery.dailySet()).first.profileId;
    await expectLater(
      explore.sendReachRequest(
        profileId: someone,
        message: 'Hello there',
        idempotencyKey: key(),
      ),
      throwsA(_perk(MeetPerks.directRequests)),
    );
    grant('premium');
    final sent = await explore.sendReachRequest(
      profileId: someone,
      message: 'Hello there',
      idempotencyKey: key(),
    );
    expect(sent.sent, isTrue);
    expect(await explore.reachRequests(inbox: false), isNotEmpty);
    // The profile says the request is waiting, and a second one is refused.
    expect((await explore.memberDetails(someone)).reach, MeetReachState.sent);
    await expectLater(
      explore.sendReachRequest(
        profileId: someone,
        message: 'Hello again',
        idempotencyKey: key(),
      ),
      throwsA(_code(ErrorCodes.meetProfileNotFound)),
    );

    // The seeded request to Ada.
    final inbox = await explore.reachRequests();
    expect(inbox, isNotEmpty);
    final asker = inbox.first.profile!.profileId;
    expect((await explore.memberDetails(asker)).reach, MeetReachState.received);
    final conversation = await explore.respondReachRequest(
      requestId: inbox.first.requestId,
      accept: true,
      idempotencyKey: key(),
    );
    expect(conversation, isNotNull);
    // Now they share a chat, which the profile names.
    final after = await explore.memberDetails(asker);
    expect(after.conversationId, conversation);
    expect(after.reach, isNull);
    await expectLater(
      explore.respondReachRequest(
        requestId: inbox.first.requestId,
        accept: false,
        idempotencyKey: key(),
      ),
      throwsA(_code(ErrorCodes.meetReachNotFound)),
    );
  });

  test('basics and mood round-trip through the own profile', () async {
    await explore.setBasics(
      const MeetBasics(heightCm: 172, zodiac: 'leo'),
      languages: <String>['en', 'yo'],
    );
    await explore.setMood('chill');
    final me = db.meet.profileOf[behavior.currentUserId]!;
    final details = await explore.memberDetails(me);
    expect(details.basics.heightCm, 172);
    expect(details.zodiac, 'leo');
    expect(details.languages, <String>['en', 'yo']);
    expect(details.mood, 'chill');
  });

  test('saving basics sends only what changed, and never wipes', () async {
    const first = MeetBasics(heightCm: 172, kids: 'have', zodiac: 'leo');
    await explore.setBasics(first);
    // Languages alone: the basics as loaded go back unchanged.
    await explore.setBasics(first, before: first, languages: <String>['en']);
    // Before unknown (the profile failed to load): only what is set is sent.
    await explore.setBasics(const MeetBasics(smoking: 'no'));
    // A null that differs from what was loaded clears that field alone.
    await explore.setBasics(
      const MeetBasics(heightCm: 172, smoking: 'no', zodiac: 'leo'),
      before: const MeetBasics(
        heightCm: 172,
        kids: 'have',
        smoking: 'no',
        zodiac: 'leo',
      ),
    );
    final me = db.meet.profileOf[behavior.currentUserId]!;
    final details = await explore.memberDetails(me);
    expect(details.basics.heightCm, 172);
    expect(details.basics.kids, isNull);
    expect(details.basics.smoking, 'no');
    expect(details.zodiac, 'leo');
    expect(details.languages, <String>['en']);
  });
}
