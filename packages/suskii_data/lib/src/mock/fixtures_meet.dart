import 'dart:async';

import 'package:clock/clock.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'meet_contact_filter.dart';

/// The Suskii Meet v5 mock world (design §6.6), held by
/// `MockDatabase.meet`. Names are first names only and recognisably
/// fictional. Photos are `illustration:` paths that the design system paints
/// as flat portraits (`SMeetIllustration`): the same person in two or three
/// scenes, never a photograph of anybody.
///
/// Situations seeded for the screens and the flows:
/// * Ada (the default mock user) is eligible with an active profile, one
///   photo of three still in review (a held photo);
/// * a pending match with Chidi expiring in 2 hours, with an empty chat;
/// * an active match with Kofi, with messages and an icebreaker round;
/// * Zainab, Femi and Ngozi already like Ada (so a like matches), Tobi sent a
///   super interest and Amaka a wink;
/// * Chidi has a live text status; Emeka (user-emeka) is a restricted sender.
class MockMeetDatabase {
  MockMeetDatabase() {
    _seed();
  }

  /// `meet.v5` in the mock. Off by default, as in 1.4.0 for everybody who
  /// is not a tester, and tests opt in. The mobile app's
  /// `mockDatabaseProvider` turns it on for builds without a backend, so the
  /// demo lands on Discover; the web mocks keep it off.
  bool v5 = false;

  /// The feature flags that are on: every M1 one. `meet.vip` (M2) is off,
  /// as on the server until its readiness checklist is complete; tests and
  /// the demo build opt in.
  final Set<MeetFeature> features = MeetFeature.values
      .where((f) => f != MeetFeature.vip)
      .toSet();

  /// Suskii Meet VIP. The billing reference by auth user id
  /// (`meet_billing_customer_ref`), the server's view by auth user id
  /// (`my_meet_subscription`), and the store's view by billing reference:
  /// when the store's period ends. The server learns the store's view only
  /// on a sync, as the real one does from RevenueCat.
  final Map<String, String> billingRefs = <String, String>{};
  final Map<String, MeetSubscription> subscriptions =
      <String, MeetSubscription>{};
  final Map<String, DateTime> storeEntitlements = <String, DateTime>{};
  final Map<String, DateTime> lastSubscriptionSync = <String, DateTime>{};

  /// The three tiers (ADR-0036). The store's view by billing reference
  /// (tier → period end), and the server's by auth user id, learned on a
  /// sync like [subscriptions].
  final Map<String, Map<String, DateTime>> storeTiers =
      <String, Map<String, DateTime>>{};
  final Map<String, Map<String, DateTime>> heldTiers =
      <String, Map<String, DateTime>>{};

  /// Explore and the perks (ADR-0038): boosts by profile (start, end),
  /// profile visits (viewed → viewer → when), member preferences by user,
  /// moods by profile, direct requests, and the last pass by viewer for a
  /// rewind.
  final Map<String, List<(DateTime, DateTime)>> boosts =
      <String, List<(DateTime, DateTime)>>{};

  /// Paid boosts (ADR-0047): what the store sold per billing reference
  /// (transaction id → product id), the transactions the server has
  /// credited, and the starts of the paid boosts in [boosts], which the free
  /// weekly boost does not count. [paidBoostsEnabled] is the server's
  /// `paid_enabled`.
  final Map<String, Map<String, String>> storeBoostPurchases =
      <String, Map<String, String>>{};
  final Set<String> creditedBoostTransactions = <String>{};
  final Set<(String, DateTime)> paidBoostStarts = <(String, DateTime)>{};
  bool paidBoostsEnabled = true;
  final Map<String, Map<String, DateTime>> visits =
      <String, Map<String, DateTime>>{};
  final Map<String, MeetMemberPrefs> memberPrefs = <String, MeetMemberPrefs>{};
  final List<MockMeetReach> reach = <MockMeetReach>[];
  final Map<String, String> lastPass = <String, String>{};
  static const List<String> chatThemes = <String>[
    'classic',
    'sunset',
    'ocean',
    'forest',
    'midnight',
    'rose',
  ];

  int guidelinesVersion = 1;
  static const String guidelinesUrl =
      'https://suskiierrand.com/legal/meet-guidelines';

  final Map<String, MeetEligibility> eligibility = <String, MeetEligibility>{};

  /// When an under-18 check-in was refused, by user id. Without a time the
  /// refusal stands.
  final Map<String, DateTime> refusedAt = <String, DateTime>{};
  final Map<String, int> acceptedGuidelines = <String, int>{};

  /// Ages by user id (the birth date never leaves the server; neither does
  /// it leave this map).
  final Map<String, int> ages = <String, int>{};

  final Map<String, MockMeetPerson> people = <String, MockMeetPerson>{};

  /// Meet profile id by auth user id.
  final Map<String, String> profileOf = <String, String>{};

  /// `from|to` → the swipe.
  final Map<String, MockMeetSwipe> swipes = <String, MockMeetSwipe>{};

  /// Today's remaining set per viewer profile, generated on first read.
  final Map<String, List<String>> dailySets = <String, List<String>>{};

  /// Nearby and Explore ids already shown today, per viewer.
  final Map<String, Set<String>> nearbySeen = <String, Set<String>>{};

  /// `meet.nearby.max_per_day`: how many new people Nearby and Explore show
  /// a member without Gold's extra tabs in a day.
  int nearbyMaxPerDay = 60;

  /// `meet.limits.likes_per_day` and `winks_per_day` for a member. A test
  /// lowers one to reach the limit without spending it.
  int likesPerDay = 50;
  int winksPerDay = 10;

  final Map<String, MockMeetMatch> matches = <String, MockMeetMatch>{};
  final Map<String, MockMeetConversation> conversations =
      <String, MockMeetConversation>{};
  int messageSeq = 100;

  /// Winks and pokes sent today, by `profile|kind`.
  final Map<String, int> signalsToday = <String, int>{};
  final List<(String from, String to, SignalKind kind)> signals =
      <(String, String, SignalKind)>[];

  /// Profiles whose received likes were read (clears the badge).
  final Set<String> likesSeen = <String>{};
  final Map<String, int> viewsToday = <String, int>{};

  final List<MockMeetStatus> statuses = <MockMeetStatus>[];
  final Map<String, MockMeetRound> rounds = <String, MockMeetRound>{};
  final Map<String, int> dailyAnswers = <String, int>{};

  /// blocker profile → blocked profile → when.
  final Map<String, Map<String, DateTime>> blocks =
      <String, Map<String, DateTime>>{};
  final List<Map<String, Object?>> reports = <Map<String, Object?>>[];

  /// Running restrictions and strike times by user id.
  final Map<String, List<MeetRestriction>> restrictions =
      <String, List<MeetRestriction>>{};
  final Map<String, List<DateTime>> strikes = <String, List<DateTime>>{};
  final Map<String, DateTime?> suspensions = <String, DateTime?>{};

  final Map<String, VerificationPose> poses = <String, VerificationPose>{};

  /// When a user was given a pose: five in 24 hours, no more.
  final Map<String, List<DateTime>> poseTimes = <String, List<DateTime>>{};
  final Set<String> biometricConsent = <String>{};

  /// The safety team's notices by user id, oldest first.
  final Map<String, List<AppNotification>> accountNotices =
      <String, List<AppNotification>>{};

  /// Users with a `location` consent on record (meet_set_area needs it).
  final Set<String> locationConsent = <String>{};

  final MeetContactFilter filter = MeetContactFilter();

  /// Ticks whenever chat state changes, so the watch streams re-read.
  final StreamController<String> changes = StreamController<String>.broadcast();

  /// Typing events by conversation id.
  final StreamController<(String, MeetTyping)> typing =
      StreamController<(String, MeetTyping)>.broadcast();

  /// Past the ids of what is seeded: from 1, the first chat to begin took the
  /// place of one of those.
  int _seq = 100;
  String nextId(String prefix) => '$prefix-${++_seq}';

  bool isBlockedPair(String a, String b) =>
      (blocks[a]?.containsKey(b) ?? false) ||
      (blocks[b]?.containsKey(a) ?? false);

  static const List<(String, String, List<String>)> _dailyQuestions =
      <(String, String, List<String>)>[
        (
          'dq_pepper',
          'How spicy?',
          <String>['Very spicy', 'A little', 'No pepper'],
        ),
      ];

  (String key, String prompt, List<String> options) get dailyQuestion =>
      _dailyQuestions.first;

  void _seed() {
    final now = clock.now().toUtc();

    MockMeetPerson person(
      String name,
      String userId, {
      required int age,
      required MeetIntent intent,
      required List<String> interests,
      required DistanceBand band,
      String area = 'Lekki, Lagos',
      ActivityBand? active = ActivityBand.today,
      bool verified = false,
      bool newHere = false,
      String? bio,
      int photos = 3,
      bool popular = false,
      List<MeetOwnPrompt> prompts = const <MeetOwnPrompt>[],
      required (
        int skin,
        int hair,
        int hairColour,
        int outfit,
        int scene,
        int extra,
      )
      art,
    }) {
      final id = 'meet-p-${name.toLowerCase()}';
      final (skin, hair, hairColour, outfit, scene, extra) = art;
      // The design system's portrait format: skin.hair.hairColour.outfit.
      // scene.pose.accessory. Traits stay; scene, pose and accessory change.
      String drawn(int i) =>
          'illustration:$skin.$hair.$hairColour.$outfit.${scene + i}.$i.'
          '${(extra + i) % 3}';
      final p = MockMeetPerson(
        profileId: id,
        userId: userId,
        firstName: name,
        age: age,
        intent: intent,
        interests: interests,
        band: band,
        areaLabel: area,
        active: active,
        verified: verified,
        newHere: newHere,
        popular: popular,
        bio: bio,
        photos: <MeetOwnPhoto>[
          for (var i = 0; i < photos; i++)
            MeetOwnPhoto(
              id: '$id-ph-${i + 1}',
              position: i,
              status: MeetPhotoStatus.approved,
              mediaPath: drawn(i),
              thumbPath: drawn(i),
            ),
        ],
        prompts: prompts,
      );
      people[id] = p;
      profileOf[userId] = id;
      eligibility[userId] = MeetEligibility.eligible;
      acceptedGuidelines[userId] = guidelinesVersion;
      ages[userId] = age;
      return p;
    }

    final ada = person(
      'Ada',
      'user-ada',
      age: 27,
      intent: MeetIntent.friendship,
      interests: <String>['afrobeats', 'cooking', 'travel'],
      band: DistanceBand.under5,
      bio: 'Suya, long walks and old Nollywood films.',
      prompts: const <MeetOwnPrompt>[
        MeetOwnPrompt(
          id: 'meet-pr-ada-1',
          promptKey: 'sunday',
          answer: 'Suya, a long walk and an old Nollywood film',
          position: 0,
          moderation: 'clean',
        ),
      ],
      photos: 2,
      art: (5, 7, 1, 2, 0, 1),
    );
    // The held photo: submitted, waiting for a person.
    ada.photos.add(
      const MeetOwnPhoto(
        id: 'meet-p-ada-ph-3',
        position: 2,
        status: MeetPhotoStatus.pendingReview,
        mediaPath: 'illustration:5.7.1.2.4.2.1',
        thumbPath: 'illustration:5.7.1.2.4.2.1',
      ),
    );

    final chidi = person(
      'Chidi',
      'user-chidi',
      age: 30,
      intent: MeetIntent.love,
      interests: <String>['football', 'afrobeats', 'tech'],
      band: DistanceBand.fiveToTen,
      area: 'Yaba, Lagos',
      verified: true,
      bio: 'Weekend five-a-side and a good playlist on the drive.',
      art: (2, 0, 0, 1, 1, 0),
    );
    final kofi = person(
      'Kofi',
      'user-kofi',
      age: 29,
      intent: MeetIntent.hangout,
      interests: <String>['cooking', 'reading'],
      band: DistanceBand.under5,
      active: ActivityBand.thisWeek,
      bio: 'I cook too much on Sundays. Help me finish it.',
      art: (1, 5, 0, 3, 3, 2),
    );
    person(
      'Emeka',
      'user-emeka',
      age: 31,
      intent: MeetIntent.friendship,
      interests: <String>['business', 'travel'],
      band: DistanceBand.tenToTwentyFive,
      area: 'Ikeja, Lagos',
      bio: 'Small business owner. Always planning the next trip.',
      art: (3, 6, 0, 6, 4, 0),
    );
    person(
      'Tobi',
      'meet-user-tobi',
      age: 31,
      intent: MeetIntent.love,
      interests: <String>['football', 'tech', 'reading'],
      band: DistanceBand.tenToTwentyFive,
      area: 'Ikeja, Lagos',
      active: ActivityBand.thisWeek,
      photos: 2,
      bio: 'Arsenal through and through. Reading on the BRT.',
      art: (4, 0, 1, 4, 2, 0),
    );
    person(
      'Kemi',
      'meet-user-kemi',
      age: 24,
      intent: MeetIntent.open,
      interests: <String>['dancing', 'photography'],
      band: DistanceBand.over50,
      area: 'Ibadan, Oyo',
      verified: true,
      popular: true,
      bio: 'Dancer by night, photographer by day.',
      prompts: const <MeetOwnPrompt>[
        MeetOwnPrompt(
          id: 'meet-pr-kemi-1',
          promptKey: 'green_flag',
          answer: 'Remembers what I said last week',
          position: 0,
          moderation: 'clean',
        ),
      ],
      art: (6, 2, 2, 7, 5, 1),
    );
    final zainab = person(
      'Zainab',
      'meet-user-zainab',
      age: 26,
      intent: MeetIntent.friendship,
      interests: <String>['afrobeats', 'art', 'coffee'],
      band: DistanceBand.under5,
      verified: true,
      newHere: true,
      bio: 'Painting Lagos street scenes, mostly in acrylic.',
      art: (3, 4, 0, 3, 2, 1),
    );
    final femi = person(
      'Femi',
      'meet-user-femi',
      age: 28,
      intent: MeetIntent.hangout,
      interests: <String>['basketball', 'movies'],
      band: DistanceBand.fiveToTen,
      area: 'Surulere, Lagos',
      popular: true,
      bio: 'Pickup basketball and too many films on a Friday.',
      art: (2, 6, 0, 0, 1, 2),
    );
    final ngozi = person(
      'Ngozi',
      'meet-user-ngozi',
      age: 33,
      intent: MeetIntent.love,
      interests: <String>['faith', 'cooking', 'travel'],
      band: DistanceBand.twentyFiveToFifty,
      area: 'Ikorodu, Lagos',
      active: null,
      bio: 'Choir on Sundays, pepper soup after.',
      art: (1, 3, 1, 4, 0, 1),
    );
    final tobi = people['meet-p-tobi']!;
    final amaka = person(
      'Amaka',
      'meet-user-amaka',
      age: 25,
      intent: MeetIntent.open,
      interests: <String>['fashion', 'nollywood'],
      band: DistanceBand.under5,
      newHere: true,
      bio: 'Thrift finds and Nollywood marathons.',
      art: (5, 1, 2, 7, 3, 1),
    );
    // More of the demo deck, so a build without a backend has a day's worth
    // of people to swipe (owner request, 2026-12-01).
    person(
      'Ifeoma',
      'meet-user-ifeoma',
      age: 29,
      intent: MeetIntent.love,
      interests: <String>['reading', 'coffee', 'travel'],
      band: DistanceBand.fiveToTen,
      area: 'Victoria Island, Lagos',
      verified: true,
      popular: true,
      bio: 'Good food, good company, no stress.',
      art: (4, 2, 0, 4, 2, 1),
    );
    person(
      'Seyi',
      'meet-user-seyi',
      age: 26,
      intent: MeetIntent.hangout,
      interests: <String>['afrobeats', 'dancing', 'movies'],
      band: DistanceBand.under5,
      newHere: true,
      bio: 'Owambe ready. Show me the best amala spot.',
      art: (3, 6, 1, 2, 5, 0),
    );
    person(
      'Aisha',
      'meet-user-aisha',
      age: 24,
      intent: MeetIntent.friendship,
      interests: <String>['art', 'photography', 'fashion'],
      band: DistanceBand.tenToTwentyFive,
      area: 'Ikoyi, Lagos',
      verified: true,
      bio: 'Sketchbook always in my bag.',
      art: (6, 4, 0, 7, 1, 1),
    );
    person(
      'Tunde',
      'meet-user-tunde',
      age: 32,
      intent: MeetIntent.love,
      interests: <String>['tech', 'business', 'football'],
      band: DistanceBand.fiveToTen,
      area: 'Gbagada, Lagos',
      active: ActivityBand.thisWeek,
      bio: 'Software by day, suya critic by night.',
      art: (2, 5, 0, 1, 4, 2),
    );
    person(
      'Bisi',
      'meet-user-bisi',
      age: 30,
      intent: MeetIntent.open,
      interests: <String>['cooking', 'faith', 'reading'],
      band: DistanceBand.twentyFiveToFifty,
      area: 'Ajah, Lagos',
      popular: true,
      bio: 'Looking for my next favourite bookshop.',
      art: (5, 3, 2, 5, 0, 1),
    );
    person(
      'Uche',
      'meet-user-uche',
      age: 27,
      intent: MeetIntent.friendship,
      interests: <String>['basketball', 'travel', 'afrobeats'],
      band: DistanceBand.under5,
      verified: true,
      bio: 'New to Lekki. Who knows a good court?',
      art: (1, 1, 0, 6, 3, 2),
    );
    person(
      'Halima',
      'meet-user-halima',
      age: 28,
      intent: MeetIntent.love,
      interests: <String>['coffee', 'fashion', 'travel'],
      band: DistanceBand.over50,
      area: 'Abuja, FCT',
      newHere: true,
      bio: 'In Lagos for work most weeks.',
      art: (4, 4, 0, 0, 2, 1),
    );
    person(
      'Dayo',
      'meet-user-dayo',
      age: 34,
      intent: MeetIntent.hangout,
      interests: <String>['movies', 'cooking', 'football'],
      band: DistanceBand.fiveToTen,
      area: 'Yaba, Lagos',
      verified: true,
      popular: true,
      bio: 'Calm guy, loud laugh.',
      art: (0, 0, 0, 3, 5, 2),
    );

    for (final liker in <MockMeetPerson>[zainab, femi, ngozi]) {
      swipes['${liker.profileId}|${ada.profileId}'] = MockMeetSwipe(
        action: SwipeAction.like,
        kind: LikeKind.like,
        at: now.subtract(const Duration(hours: 5)),
      );
    }
    swipes['${tobi.profileId}|${ada.profileId}'] = MockMeetSwipe(
      action: SwipeAction.like,
      kind: LikeKind.superInterest,
      at: now.subtract(const Duration(hours: 2)),
    );
    signals.add((amaka.profileId, ada.profileId, SignalKind.wink));
    viewsToday[ada.profileId] = 4;

    // Explore: Chidi shows the VIP badge, Zainab and Femi are boosted (the
    // spotlight and the Featured row), and Amaka sent Ada a direct request.
    chidi.vip = true;
    for (final id in <String>['meet-p-zainab', 'meet-p-femi']) {
      boosts[id] = <(DateTime, DateTime)>[
        (now, now.add(const Duration(minutes: 30))),
      ];
    }
    reach.add(
      MockMeetReach(
        id: 'meet-r-1',
        from: amaka.profileId,
        to: ada.profileId,
        message: 'Hi Ada! I loved your Sunday answer. Coffee sometime?',
        createdAt: now.subtract(const Duration(hours: 3)),
        expiresAt: now.add(const Duration(days: 6)),
      ),
    );
    visits[ada.profileId] = <String, DateTime>{
      chidi.profileId: now.subtract(const Duration(hours: 1)),
      zainab.profileId: now.subtract(const Duration(hours: 5)),
    };

    // A pending match with Chidi, two hours left, nobody has written yet.
    _match(
      'meet-m-1',
      'meet-c-1',
      ada,
      chidi,
      status: MeetMatchStatus.pending,
      matchedAt: now.subtract(const Duration(hours: 22)),
      expiresAt: now.add(const Duration(hours: 2)),
    );
    // An active match with Kofi, with a conversation and a game round.
    final kofiConv = _match(
      'meet-m-2',
      'meet-c-2',
      ada,
      kofi,
      status: MeetMatchStatus.active,
      matchedAt: now.subtract(const Duration(days: 1)),
      expiresAt: now,
    );
    MockMeetMessage say(MockMeetPerson from, String body, Duration ago) =>
        MockMeetMessage(
          id: ++messageSeq,
          sender: from.profileId,
          kind: MeetMessageKind.text,
          body: body,
          at: now.subtract(ago),
        );
    kofiConv.messages.addAll(<MockMeetMessage>[
      say(
        kofi,
        'Hi! I saw you like cooking too. What do you make?',
        const Duration(hours: 3),
      ),
      say(
        ada,
        'Mostly jollof, and a pepper soup when it rains.',
        const Duration(hours: 2, minutes: 50),
      ),
    ]);
    rounds['meet-r-1'] = MockMeetRound(
      id: 'meet-r-1',
      conversationId: kofiConv.id,
      gameKey: 'this_or_that',
      prompt: 'Jollof rice or fried rice?',
      options: const <String>['Jollof rice', 'Fried rice'],
      startedBy: kofi.profileId,
      createdAt: now.subtract(const Duration(hours: 2, minutes: 40)),
    );
    kofiConv.messages.add(
      MockMeetMessage(
        id: ++messageSeq,
        sender: kofi.profileId,
        kind: MeetMessageKind.game,
        payload: const <String, dynamic>{'round_id': 'meet-r-1'},
        at: now.subtract(const Duration(hours: 2, minutes: 40)),
      ),
    );
    kofiConv.messages.add(
      say(
        kofi,
        'Haha, your turn on the game!',
        const Duration(hours: 2, minutes: 39),
      ),
    );
    kofiConv.lastRead[ada.profileId] = kofiConv.messages[1].id;
    kofiConv.lastRead[kofi.profileId] = kofiConv.messages[1].id;

    statuses.add(
      MockMeetStatus(
        id: 'meet-s-1',
        profileId: chidi.profileId,
        kind: StatusKind.text,
        body: 'Who else is at the Lekki food fair this weekend?',
        backgroundKey: 'g3',
        createdAt: now.subtract(const Duration(hours: 3)),
        audience: StatusAudience.matches,
        state: StatusState.live,
      ),
    );

    // A restricted sender: three blocked messages earlier today.
    restrictions['user-emeka'] = <MeetRestriction>[
      MeetRestriction(
        scope: MeetRestrictionScope.messages,
        endsAt: now.add(const Duration(hours: 20)),
      ),
      MeetRestriction(
        scope: MeetRestrictionScope.newConversations,
        endsAt: now.add(const Duration(hours: 20)),
      ),
    ];
  }

  MockMeetConversation _match(
    String matchId,
    String conversationId,
    MockMeetPerson a,
    MockMeetPerson b, {
    required MeetMatchStatus status,
    required DateTime matchedAt,
    required DateTime expiresAt,
  }) {
    swipes['${a.profileId}|${b.profileId}'] = MockMeetSwipe(
      action: SwipeAction.like,
      kind: LikeKind.like,
      at: matchedAt,
    );
    swipes['${b.profileId}|${a.profileId}'] = MockMeetSwipe(
      action: SwipeAction.like,
      kind: LikeKind.like,
      at: matchedAt,
    );
    matches[matchId] = MockMeetMatch(
      id: matchId,
      a: a.profileId,
      b: b.profileId,
      status: status,
      matchedAt: matchedAt,
      expiresAt: expiresAt,
      conversationId: conversationId,
    );
    return conversations[conversationId] = MockMeetConversation(
      id: conversationId,
      a: a.profileId,
      b: b.profileId,
      matchId: matchId,
      openedAt: matchedAt,
    );
  }
}

/// A Meet profile in the mock, mutable as the server's row is.
class MockMeetPerson {
  MockMeetPerson({
    required this.profileId,
    required this.userId,
    required this.firstName,
    required this.age,
    required this.intent,
    required this.interests,
    required this.band,
    required this.areaLabel,
    required this.active,
    required this.verified,
    required this.newHere,
    this.popular = false,
    required this.bio,
    required List<MeetOwnPhoto> photos,
    required List<MeetOwnPrompt> prompts,
  }) : photos = List<MeetOwnPhoto>.of(photos),
       prompts = List<MeetOwnPrompt>.of(prompts);

  final String profileId;
  final String userId;
  String? firstName;
  final int age;
  MeetIntent? intent;
  MeetGender? gender;
  bool showGender = false;
  List<String> interests;

  /// The band from the default viewer (the mock has no geometry).
  DistanceBand band;
  String? areaLabel;

  /// Null for the seeded people, who may set theirs at once.
  DateTime? areaSetAt;
  String? cityCode = 'LOS';
  ActivityBand? active;
  bool verified;
  bool newHere;

  /// The `popular` card tag (the server's is computed from activity).
  bool popular;
  String? bio;
  bool discoverable = true;
  bool paused = false;
  bool held = false;
  final List<MeetOwnPhoto> photos;
  final List<MeetOwnPrompt> prompts;
  MeetPrivacy privacy = const MeetPrivacy();
  MeetDiscoveryPrefs prefs = const MeetDiscoveryPrefs();
  bool sensitiveConsent = false;

  /// Explore (ADR-0038). The mock has no geometry, so distance follows the
  /// band; presence, mood, basics and star sign are seeded from the name so
  /// the demo is the same on every run.
  late bool online = active == ActivityBand.today && _seed.isEven;
  late String? mood = _seed % 3 == 0
      ? kMeetMoods[_seed % kMeetMoods.length]
      : null;
  late MeetBasics basics = MeetBasics(
    heightCm: 155 + _seed % 35,
    kids: MeetBasics.kidsValues[_seed % MeetBasics.kidsValues.length],
    smoking: 'no',
    drinking: MeetBasics.drinkingValues[_seed % 3],
    work: MeetBasics.workValues[_seed % MeetBasics.workValues.length],
    education:
        MeetBasics.educationValues[_seed % MeetBasics.educationValues.length],
    zodiac: MeetBasics.zodiacValues[_seed % 12],
  );
  late List<String> languages = <String>[
    'en',
    if (_seed.isOdd) 'yo' else 'pcm',
  ];

  /// Shows the VIP badge (a VIP who has not hidden it).
  bool vip = false;

  int get _seed => (firstName ?? profileId).codeUnits.fold(0, (a, b) => a + b);

  int get km => switch (band) {
    DistanceBand.under5 => 1 + _seed % 4,
    DistanceBand.fiveToTen => 5 + _seed % 5,
    DistanceBand.tenToTwentyFive => 10 + _seed % 15,
    DistanceBand.twentyFiveToFifty => 25 + _seed % 25,
    DistanceBand.over50 => 50 + _seed % 40,
  };

  List<MeetOwnPhoto> get approvedPhotos =>
      photos.where((p) => p.status == MeetPhotoStatus.approved).toList()
        ..sort((a, b) => a.position.compareTo(b.position));

  MeetProfileStatus get status {
    final named = (firstName ?? '').trim().isNotEmpty;
    if (named && approvedPhotos.isNotEmpty && areaLabel != null) {
      return MeetProfileStatus.active;
    }
    if (photos.any((p) => p.status != MeetPhotoStatus.removed)) {
      return MeetProfileStatus.pendingReview;
    }
    return MeetProfileStatus.draft;
  }

  List<MeetCompletenessStep> get completeness => <MeetCompletenessStep>[
    if (approvedPhotos.isEmpty) MeetCompletenessStep.photo,
    if (areaLabel == null) MeetCompletenessStep.area,
    if (bio == null) MeetCompletenessStep.bio,
    if (interests.isEmpty) MeetCompletenessStep.interests,
    if (prompts.isEmpty) MeetCompletenessStep.prompt,
  ];

  bool get visible =>
      status == MeetProfileStatus.active && discoverable && !paused && !held;
}

class MockMeetSwipe {
  MockMeetSwipe({required this.action, required this.kind, required this.at});

  final SwipeAction action;
  final LikeKind kind;
  final DateTime at;
}

class MockMeetMatch {
  MockMeetMatch({
    required this.id,
    required this.a,
    required this.b,
    required this.status,
    required this.matchedAt,
    required this.expiresAt,
    required this.conversationId,
  });

  final String id;
  final String a;
  final String b;
  MeetMatchStatus status;
  final DateTime matchedAt;
  final DateTime expiresAt;
  final String conversationId;
  bool closed = false;

  String other(String me) => me == a ? b : a;

  bool liveAt(DateTime now) =>
      !closed &&
      (status == MeetMatchStatus.active ||
          (status == MeetMatchStatus.pending && expiresAt.isAfter(now)));
}

class MockMeetConversation {
  MockMeetConversation({
    required this.id,
    required this.a,
    required this.b,
    required this.matchId,
    required this.openedAt,
  });

  final String id;
  final String a;
  final String b;
  final String? matchId;
  final DateTime openedAt;
  MeetConversationStatus status = MeetConversationStatus.open;
  final List<MockMeetMessage> messages = <MockMeetMessage>[];
  final Map<String, int> lastRead = <String, int>{};

  String other(String me) => me == a ? b : a;
  bool has(String profileId) => profileId == a || profileId == b;
}

class MockMeetMessage {
  MockMeetMessage({
    required this.id,
    required this.sender,
    required this.kind,
    required this.at,
    this.body,
    this.payload = const <String, dynamic>{},
  });

  final int id;
  final String sender;
  final MeetMessageKind kind;
  final String? body;
  final Map<String, dynamic> payload;
  final DateTime at;
  bool removed = false;

  /// reacting profile → emoji.
  final Map<String, String> reactions = <String, String>{};
}

class MockMeetStatus {
  MockMeetStatus({
    required this.id,
    required this.profileId,
    required this.kind,
    required this.createdAt,
    required this.audience,
    required this.state,
    this.body,
    this.backgroundKey,
  });

  final String id;
  final String profileId;
  final StatusKind kind;
  final String? body;
  final String? backgroundKey;
  final DateTime createdAt;
  final StatusAudience audience;
  StatusState state;
  final Set<String> viewers = <String>{};
  final Map<String, DateTime> viewedAt = <String, DateTime>{};

  DateTime get expiresAt => createdAt.add(const Duration(hours: 24));
}

class MockMeetRound {
  MockMeetRound({
    required this.id,
    required this.conversationId,
    required this.gameKey,
    required this.prompt,
    required this.options,
    required this.startedBy,
    required this.createdAt,
  });

  final String id;
  final String conversationId;
  final String gameKey;
  final String prompt;
  final List<String>? options;
  final String startedBy;
  final DateTime createdAt;
  final Map<String, GameAnswerInput> answers = <String, GameAnswerInput>{};

  DateTime get expiresAt => createdAt.add(const Duration(hours: 24));

  GameRoundState stateAt(DateTime now) => answers.length >= 2
      ? GameRoundState.revealed
      : (expiresAt.isAfter(now)
            ? GameRoundState.waiting
            : GameRoundState.expired);
}

/// A direct request (Premium), `meet_reach_requests`.
class MockMeetReach {
  MockMeetReach({
    required this.id,
    required this.from,
    required this.to,
    required this.message,
    required this.createdAt,
    required this.expiresAt,
  });

  final String id;
  final String from;
  final String to;
  final String message;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// `pending`, `accepted` or `declined`.
  String status = 'pending';
  String? conversationId;
}
