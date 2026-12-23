part of 'mock_repositories.dart';

/// The tiers and perks the caller holds, as `private.meet_entitlements` and
/// `private.meet_has_perk` answer them: the tiers learned on a sync, and the
/// legacy single VIP subscription as `vip`. Gold includes Premium.
extension _MeetTiers on _MockMeetRepo {
  Map<String, DateTime> _heldTiers() {
    final now = _now;
    final held = <String, DateTime>{
      for (final e
          in (meet.heldTiers[_uid] ?? const <String, DateTime>{}).entries)
        if (e.value.isAfter(now)) e.key: e.value,
    };
    final legacy = meet.subscriptions[_uid];
    final ends = legacy?.currentPeriodEndsAt;
    if ((legacy?.isVip ?? false) && ends != null && ends.isAfter(now)) {
      held.putIfAbsent(MeetTier.vip.wire, () => ends);
    }
    return held;
  }

  Set<String> _perks() {
    final held = _heldTiers();
    return <String>{
      if (held.containsKey(MeetTier.premium.wire) ||
          held.containsKey(MeetTier.gold.wire))
        ...MeetPerks.premium,
      if (held.containsKey(MeetTier.gold.wire)) ...MeetPerks.gold,
      if (held.containsKey(MeetTier.vip.wire)) ...MeetPerks.vip,
    };
  }

  void _requirePerk(String perk) {
    if (!_perks().contains(perk)) {
      throw AppError(ErrorCodes.meetPerkRequired, details: perk);
    }
  }
}

/// Explore and the perks over the mock world (ADR-0036, ADR-0038), with the
/// server's rules: Explore's spotlight is whoever is boosted, the grid puts
/// VIP badges first then by distance, the likers and visitors need their
/// perks, a boost is once a week for Gold, and a direct request is screened
/// like a message.
class MockMeetExploreRepository extends _MockMeetRepo
    implements MeetExploreRepository {
  MockMeetExploreRepository(super.db, super.behavior);

  bool _boosted(String profileId) {
    final now = _now;
    return (meet.boosts[profileId] ?? const <(DateTime, DateTime)>[]).any(
      (b) => !now.isBefore(b.$1) && now.isBefore(b.$2),
    );
  }

  ExploreCard _explore(
    MockMeetPerson p, {
    bool full = true,
    DateTime? at,
    bool superInterest = false,
  }) {
    final photos = <MeetPhotoRef>[
      for (final ph in p.approvedPhotos) ?_photoRef(ph),
    ];
    final first = p.approvedPhotos.firstOrNull;
    return ExploreCard(
      profileId: p.profileId,
      firstName: p.firstName ?? '',
      age: p.age,
      verified: p.verified,
      photo: first == null ? null : _photoRef(first, full: false),
      vip: p.vip,
      online: p.online,
      km: p.km,
      mood: p.mood,
      areaLabel: full ? p.areaLabel : null,
      active: full ? p.active : null,
      intent: full ? p.intent : null,
      bio: full ? p.bio : null,
      photos: full ? photos : const <MeetPhotoRef>[],
      tags: full
          ? <String>[if (p.newHere) 'new_here', if (p.popular) 'trending']
          : const <String>[],
      at: at,
      superInterest: superInterest,
    );
  }

  List<MockMeetPerson> _pool(MockMeetPerson me) => <MockMeetPerson>[
    for (final p in meet.people.values)
      if (p.profileId != me.profileId &&
          p.visible &&
          _reachable(me.profileId, p.profileId) &&
          !meet.swipes.containsKey('${me.profileId}|${p.profileId}'))
        p,
  ];

  @override
  Future<ExplorePage> explore({
    ExploreTab tab = ExploreTab.nearby,
    int offset = 0,
    int limit = 24,
  }) async {
    await gate();
    _require(feature: MeetFeature.nearby, needProfile: true);
    if (offset < 0 || offset > 480 || limit < 1 || limit > 50) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final me = _me;
    final pool = _pool(me);
    final spotlight = <MockMeetPerson>[
      for (final p in pool)
        if (_boosted(p.profileId)) p,
    ];
    final rest =
        <MockMeetPerson>[
          for (final p in pool)
            if (!spotlight.contains(p) &&
                switch (tab) {
                  ExploreTab.nearby => true,
                  ExploreTab.online => p.online,
                  ExploreTab.popular => true,
                  ExploreTab.newHere => p.newHere,
                  ExploreTab.sameGoal => p.intent == me.intent,
                })
              p,
        ]..sort((a, b) {
          if (tab == ExploreTab.popular && a.popular != b.popular) {
            return a.popular ? -1 : 1;
          }
          if (a.vip != b.vip) return a.vip ? -1 : 1;
          return a.km.compareTo(b.km);
        });
    // `meet.nearby.max_per_day`: without Gold's extra tabs, people not yet
    // shown today take room, and with none left the page stops at those
    // already seen and the feed says when it refreshes.
    final capped = !_perks().contains(MeetPerks.extraTabs);
    final seen = meet.nearbySeen.putIfAbsent(me.profileId, () => <String>{});
    final room = capped ? math.max(0, meet.nearbyMaxPerDay - seen.length) : 500;
    final page = <MockMeetPerson>[];
    var fresh = 0;
    for (final p in rest.skip(offset).take(limit)) {
      final isNew = !seen.contains(p.profileId);
      if (isNew && fresh >= room) continue;
      if (isNew) fresh++;
      page.add(p);
    }
    if (capped) seen.addAll(<String>[for (final p in page) p.profileId]);
    final today = _now.toLocal();
    final areas = <String, int>{};
    for (final p in pool) {
      final label = p.areaLabel;
      if (label != null) areas[label] = (areas[label] ?? 0) + 1;
    }
    final sortedAreas = areas.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ExplorePage(
      spotlight: <ExploreCard>[for (final p in spotlight) _explore(p)],
      items: <ExploreCard>[for (final p in page) _explore(p)],
      nextOffset: page.length == limit ? offset + limit : null,
      refreshesAt: capped && room - fresh <= 0
          ? DateTime(today.year, today.month, today.day + 1).toUtc()
          : null,
      areas: <ExploreArea>[
        for (final a in sortedAreas)
          ExploreArea(
            areaLabel: a.key,
            cityCode: a.key.split(',').first.toUpperCase(),
            count: a.value,
          ),
      ],
    );
  }

  @override
  Future<List<ExploreCard>> featured({int limit = 20}) async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    final me = _me;
    return <ExploreCard>[
      for (final p in meet.people.values)
        if (p.profileId != me.profileId &&
            p.visible &&
            _reachable(me.profileId, p.profileId) &&
            _boosted(p.profileId))
          _explore(p, full: false),
    ].take(limit).toList();
  }

  List<String> _likers(String me) =>
      <String>[
            for (final e in meet.swipes.entries)
              if (e.key.endsWith('|$me') && e.value.action == SwipeAction.like)
                e.key.split('|').first,
          ]
          .where(
            (id) => !meet.swipes.containsKey('$me|$id') && _reachable(me, id),
          )
          .toList();

  @override
  Future<MeetActivityCounts> activityCounts() async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    final me = _me.profileId;
    final perks = _perks();
    return MeetActivityCounts(
      likes: _likers(me).length,
      matches: meet.matches.values
          .where((m) => !m.closed && (m.a == me || m.b == me))
          .length,
      views: (meet.visits[me] ?? const <String, DateTime>{}).keys
          .where((v) => _reachable(me, v))
          .length,
      canSeeLikes: perks.contains(MeetPerks.seeLikes),
      canSeeViews: perks.contains(MeetPerks.profileVisitors),
    );
  }

  @override
  Future<List<ExploreCard>> likesReceived({int limit = 30}) async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    _requirePerk(MeetPerks.seeLikes);
    _checkLimit(limit);
    final me = _me.profileId;
    return <ExploreCard>[
      for (final id in _likers(me))
        _explore(
          meet.people[id]!,
          full: false,
          at: meet.swipes['$id|$me']!.at,
          superInterest: meet.swipes['$id|$me']!.kind == LikeKind.superInterest,
        ),
    ].take(limit).toList();
  }

  @override
  Future<List<ExploreCard>> profileVisitors({int limit = 30}) async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    _requirePerk(MeetPerks.profileVisitors);
    _checkLimit(limit);
    final me = _me.profileId;
    final visits =
        (meet.visits[me] ?? const <String, DateTime>{}).entries
            .where((e) => meet.people[e.key] != null && _reachable(me, e.key))
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    return <ExploreCard>[
      for (final v in visits.take(limit))
        _explore(meet.people[v.key]!, full: false, at: v.value),
    ];
  }

  @override
  Future<MeetMemberDetails> memberDetails(String profileId) async {
    await gate();
    _require(needProfile: true);
    final me = _me;
    final p = meet.people[profileId];
    if (p == null) throw const AppError(ErrorCodes.meetProfileNotFound);
    if (profileId != me.profileId) {
      if (!_reachable(me.profileId, profileId) ||
          p.status != MeetProfileStatus.active) {
        throw const AppError(ErrorCodes.meetProfileNotFound);
      }
      meet.viewsToday[profileId] = (meet.viewsToday[profileId] ?? 0) + 1;
      final private = meet.memberPrefs[_uid]?.browsePrivately ?? false;
      if (!private) {
        meet.visits.putIfAbsent(
          profileId,
          () => <String, DateTime>{},
        )[me.profileId] = _now;
      }
    }
    final other = profileId != me.profileId;
    final reach = other ? _reachBetween(me.profileId, profileId) : null;
    return MeetMemberDetails(
      card: _card(p),
      online: p.online,
      km: other ? p.km : null,
      mood: p.mood,
      vip: p.vip,
      basics: p.basics,
      languages: p.languages,
      zodiac: p.basics.zodiac,
      viewerZodiac: me.basics.zodiac,
      conversationId: other ? _openConversation(me.profileId, profileId) : null,
      reach: reach == null
          ? null
          : reach.status == 'declined'
          ? MeetReachState.notAccepted
          : reach.from == me.profileId
          ? MeetReachState.sent
          : MeetReachState.received,
    );
  }

  /// The open conversation between two profiles, as `meet_get_profile`.
  String? _openConversation(String me, String them) => meet.conversations.values
      .where(
        (c) =>
            c.status == MeetConversationStatus.open &&
            ((c.a == me && c.b == them) || (c.a == them && c.b == me)),
      )
      .firstOrNull
      ?.id;

  /// The newest request between two profiles that still stands in the way
  /// of a new one: pending either way, or the caller's turned down.
  MockMeetReach? _reachBetween(String me, String them) => meet.reach.reversed
      .where(
        (r) =>
            (r.from == me &&
                r.to == them &&
                (r.status == 'declined' ||
                    (r.status == 'pending' && r.expiresAt.isAfter(_now)))) ||
            (r.from == them &&
                r.to == me &&
                r.status == 'pending' &&
                r.expiresAt.isAfter(_now)),
      )
      .firstOrNull;

  @override
  Future<MeetBasics> setBasics(
    MeetBasics basics, {
    MeetBasics? before,
    List<String>? languages,
    bool sensitiveConsent = false,
  }) async {
    await gate();
    _require();
    final me = _me;
    final h = basics.heightCm;
    if ((h != null &&
            (h < MeetBasics.minHeightCm || h > MeetBasics.maxHeightCm)) ||
        (languages != null &&
            (languages.length > MeetBasics.maxLanguages ||
                languages.any(
                  (l) => !MeetBasics.languageValues.contains(l),
                )))) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    // As `meet_set_basics`: an absent key is left alone, a null clears.
    final changes = basics.toJsonChangedFrom(before);
    if (changes['ethnicity'] != null && !me.sensitiveConsent) {
      if (!sensitiveConsent) throw const AppError(ErrorCodes.consentRequired);
      me.sensitiveConsent = true;
    }
    me.basics = MeetBasics.fromJson(<String, dynamic>{
      ...me.basics.toJson(),
      ...changes,
    });
    if (languages != null) me.languages = languages.toSet().toList();
    return me.basics;
  }

  @override
  Future<MeetMoodResult> setMood(String? mood) async {
    await gate();
    _require();
    if (mood != null && !kMeetMoods.contains(mood)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    _me.mood = mood;
    return MeetMoodResult(
      mood: mood,
      until: mood == null ? null : _now.add(const Duration(hours: 24)),
    );
  }

  static const Duration _boostLength = Duration(minutes: 30);
  static const Duration _boostEvery = Duration(days: 7);

  @override
  Future<MeetBoostStatus> boostStatus() async {
    await gate();
    _require(feature: MeetFeature.discovery);
    final now = _now;
    final mine = meet.boosts[_me.profileId] ?? const <(DateTime, DateTime)>[];
    final running = mine.any((b) => !now.isBefore(b.$1) && now.isBefore(b.$2));
    // A paid boost queued behind the running one extends what is shown.
    final active = !running
        ? null
        : mine
              .where((b) => now.isBefore(b.$2))
              .map((b) => b.$2)
              .fold<DateTime?>(
                null,
                (a, b) => a == null || b.isAfter(a) ? b : a,
              );
    final last = mine
        .where((b) => !meet.paidBoostStarts.contains((_me.profileId, b.$1)))
        .map((b) => b.$1)
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final next = last?.add(_boostEvery);
    return MeetBoostStatus(
      hasPerk: _perks().contains(MeetPerks.weeklyBoost),
      activeUntil: active,
      nextFreeAt: next != null && next.isAfter(now) ? next : null,
      minutes: _boostLength.inMinutes,
      paidEnabled: meet.paidBoostsEnabled,
    );
  }

  @override
  Future<MeetBoostResult> boost({required String idempotencyKey}) =>
      idempotent('meet_boost', idempotencyKey, () async {
        await gate();
        _require(feature: MeetFeature.discovery, needProfile: true);
        _requirePerk(MeetPerks.weeklyBoost);
        final status = await boostStatus();
        if (!status.freeAvailableAt(_now)) {
          throw const AppError(ErrorCodes.meetBoostUnavailable);
        }
        final ends = _now.add(_boostLength);
        meet.boosts
            .putIfAbsent(_me.profileId, () => <(DateTime, DateTime)>[])
            .add((_now, ends));
        return MeetBoostResult(boostId: meet.nextId('meet-b'), endsAt: ends);
      });

  @override
  Future<MeetRewindResult> rewind({required String idempotencyKey}) =>
      idempotent('meet_rewind', idempotencyKey, () async {
        await gate();
        _require(feature: MeetFeature.discovery, needProfile: true);
        _requirePerk(MeetPerks.rewind);
        final me = _me.profileId;
        final target = meet.lastPass[me];
        final swipe = target == null ? null : meet.swipes['$me|$target'];
        if (target == null ||
            swipe == null ||
            swipe.action != SwipeAction.pass ||
            _now.difference(swipe.at) > const Duration(hours: 24)) {
          throw const AppError(ErrorCodes.meetNothingToRewind);
        }
        meet.swipes.remove('$me|$target');
        meet.lastPass.remove(me);
        final p = meet.people[target];
        return MeetRewindResult(
          profileId: target,
          card: p != null && _reachable(me, target) ? _card(p) : null,
        );
      });

  MeetMemberPrefs _prefs() {
    final saved = meet.memberPrefs[_uid] ?? const MeetMemberPrefs();
    final themed = _perks().contains(MeetPerks.chatThemes);
    return MeetMemberPrefs(
      browsePrivately: saved.browsePrivately,
      showVipBadge: saved.showVipBadge,
      allowRequests: saved.allowRequests,
      chatTheme: saved.chatTheme,
      effectiveTheme: themed ? saved.chatTheme : 'classic',
      themes: MockMeetDatabase.chatThemes,
    );
  }

  @override
  Future<MeetMemberPrefs> memberPrefs() async {
    await gate();
    _require();
    return _prefs();
  }

  @override
  Future<MeetMemberPrefs> setMemberPrefs(MeetMemberPrefsPatch patch) async {
    await gate();
    _require();
    final theme = patch.chatTheme;
    if (theme != null && !MockMeetDatabase.chatThemes.contains(theme)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    if (theme != null && theme != 'classic') {
      _requirePerk(MeetPerks.chatThemes);
    }
    final now = meet.memberPrefs[_uid] ?? const MeetMemberPrefs();
    meet.memberPrefs[_uid] = MeetMemberPrefs(
      browsePrivately: patch.browsePrivately ?? now.browsePrivately,
      showVipBadge: patch.showVipBadge ?? now.showVipBadge,
      allowRequests: patch.allowRequests ?? now.allowRequests,
      chatTheme: theme ?? now.chatTheme,
    );
    final mine = _mine;
    if (mine != null) {
      mine.vip =
          _perks().contains(MeetPerks.vipBadge) &&
          meet.memberPrefs[_uid]!.showVipBadge;
    }
    return _prefs();
  }

  @override
  Future<MeetReachSendResult> sendReachRequest({
    required String profileId,
    required String message,
    required String idempotencyKey,
  }) => idempotent('meet_send_reach_request', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.chat, needProfile: true);
    _requirePerk(MeetPerks.directRequests);
    final me = _me.profileId;
    final body = message.trim();
    if (body.isEmpty || body.length > 300) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final target = meet.people[profileId];
    final targetPrefs = target == null ? null : meet.memberPrefs[target.userId];
    if (target == null ||
        profileId == me ||
        !_reachable(me, profileId) ||
        !(targetPrefs?.allowRequests ?? true) ||
        _reachBetween(me, profileId) != null ||
        _openConversation(me, profileId) != null) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    // Any 24 hours, not the day: the one limit that has no midnight.
    final dayAgo = _now.subtract(const Duration(hours: 24));
    if (meet.reach
            .where((r) => r.from == me && r.createdAt.isAfter(dayAgo))
            .length >=
        10) {
      throw const AppError(ErrorCodes.meetDailyLimit);
    }
    final verdict = meet.filter.screen(body, surface: 'reach_note');
    if (verdict.action != 'allow') {
      return MeetReachSendResult(status: 'blocked', reason: verdict.category);
    }
    final id = meet.nextId('meet-r');
    meet.reach.add(
      MockMeetReach(
        id: id,
        from: me,
        to: profileId,
        message: body,
        createdAt: _now,
        expiresAt: _now.add(const Duration(days: 7)),
      ),
    );
    return MeetReachSendResult(status: 'sent', requestId: id);
  }, argsHash: '$profileId|$message');

  @override
  Future<List<MeetReachRequest>> reachRequests({bool inbox = true}) async {
    await gate();
    _require(feature: MeetFeature.chat);
    final me = _me.profileId;
    final now = _now;
    final rows = inbox
        ? _pendingRequestsTo(me)
        : meet.reach.where((r) => r.from == me);
    return <MeetReachRequest>[
      for (final r in rows.toList().reversed)
        MeetReachRequest(
          requestId: r.id,
          message: r.message,
          status: inbox
              ? 'pending'
              : r.status == 'pending' && !r.expiresAt.isAfter(now)
              ? 'expired'
              : r.status == 'declined'
              ? 'not_accepted'
              : r.status,
          createdAt: r.createdAt,
          expiresAt: r.expiresAt,
          conversationId: inbox ? null : r.conversationId,
          // Nobody the caller may not see any more, as on the server.
          profile: _reachable(me, inbox ? r.from : r.to)
              ? _explore(meet.people[inbox ? r.from : r.to]!, full: false)
              : null,
        ),
    ];
  }

  @override
  Future<String?> respondReachRequest({
    required String requestId,
    required bool accept,
    required String idempotencyKey,
  }) async => (await idempotent<({String? conversationId})>(
    'meet_respond_reach_request',
    idempotencyKey,
    () async {
      await gate();
      _require(feature: MeetFeature.chat, needProfile: true);
      final me = _me.profileId;
      final r = meet.reach
          .where(
            (r) =>
                r.id == requestId &&
                r.to == me &&
                r.status == 'pending' &&
                r.expiresAt.isAfter(_now),
          )
          .firstOrNull;
      if (r == null) throw const AppError(ErrorCodes.meetReachNotFound);
      if (!accept) {
        r.status = 'declined';
        return (conversationId: null);
      }
      final matchId = meet.nextId('meet-m');
      final convId = meet.nextId('meet-c');
      meet.matches[matchId] = MockMeetMatch(
        id: matchId,
        a: r.from,
        b: me,
        status: MeetMatchStatus.active,
        matchedAt: _now,
        expiresAt: _now.add(_meetMatchWindow),
        conversationId: convId,
      );
      meet.conversations[convId] = MockMeetConversation(
        id: convId,
        a: r.from,
        b: me,
        matchId: matchId,
        openedAt: _now,
      );
      r
        ..status = 'accepted'
        ..conversationId = convId;
      _changed('reach');
      return (conversationId: convId);
    },
    argsHash: '$requestId|$accept',
  )).conversationId;

  @override
  Future<List<MeetAreaCount>> areaMap() async {
    await gate();
    _require(feature: MeetFeature.nearby, needProfile: true);
    _requirePerk(MeetPerks.fullMap);
    final counts = <String, int>{};
    for (final p in _pool(_me)) {
      final label = p.areaLabel;
      if (label != null) counts[label] = (counts[label] ?? 0) + 1;
    }
    return <MeetAreaCount>[
      for (final e in counts.entries)
        if (e.value >= 1)
          MeetAreaCount(
            cityCode: e.key.split(',').first.toUpperCase(),
            areaLabel: e.key,
            count: e.value,
          ),
    ]..sort((a, b) => b.count.compareTo(a.count));
  }
}
