part of 'mock_repositories.dart';

/// ---------------------------------------------------------------------------
/// Suskii Meet v5, M1 (design §6.6). The mocks mirror the server's rules:
/// the same error codes, the same limits and 24-hour timers, the contact
/// filter (a Dart port tested against the shared vectors), refusals returned
/// rather than raised, and idempotent replays through [_MockRepo.idempotent].
/// ---------------------------------------------------------------------------

/// Daily allowances as the server's defaults (`meet.limits.*`).
const int _meetSuperInterestsPerDay = 1;
const int _meetPokesPerDay = 20;
const int _meetPhotosMax = 6;
const int _meetStatusesPerDay = 3;
const int _meetFreeRoundsPerDay = 5;
const Duration _meetMatchWindow = Duration(hours: 24);

/// How long an under-18 answer is given before the date may be tried again.
const Duration _meetRefusalWindow = Duration(days: 30);

abstract class _MockMeetRepo extends _MockRepo {
  _MockMeetRepo(super.db, super.behavior);

  MockMeetDatabase get meet => db.meet;

  String get _uid => behavior.currentUserId;

  /// The caller's Meet profile, or null before onboarding.
  MockMeetPerson? get _mine {
    final id = meet.profileOf[_uid];
    return id == null ? null : meet.people[id];
  }

  MockMeetPerson get _me =>
      _mine ?? (throw const AppError(ErrorCodes.meetProfileIncomplete));

  DateTime get _now => serverNow();

  /// The caller's eligibility as `meet_get_state` tells it: a refusal lasts
  /// 30 days and then reads as [MeetEligibility.none]. That only allows
  /// another check-in: [_require] refuses until one passes.
  MeetEligibility get _eligibility {
    final status = meet.eligibility[_uid] ?? MeetEligibility.none;
    final since = meet.refusedAt[_uid];
    return status == MeetEligibility.refused &&
            since != null &&
            !_now.isBefore(since.add(_meetRefusalWindow))
        ? MeetEligibility.none
        : status;
  }

  /// `private.meet_require_access`: Meet on, eligible, current guidelines,
  /// not suspended, the feature on and (when asked) an active profile.
  void _require({
    MeetFeature? feature,
    bool needProfile = false,
    bool safety = false,
  }) {
    if (!meet.v5) throw const AppError(ErrorCodes.featureUnavailable);
    switch (meet.eligibility[_uid]) {
      case MeetEligibility.eligible:
        break;
      case MeetEligibility.refused:
      case MeetEligibility.unavailable:
        throw const AppError(ErrorCodes.meetUnavailable);
      case MeetEligibility.none:
      case null:
        throw const AppError(ErrorCodes.meetEligibilityRequired);
    }
    if ((meet.acceptedGuidelines[_uid] ?? 0) < meet.guidelinesVersion) {
      throw const AppError(ErrorCodes.meetGuidelinesOutdated);
    }
    if (!safety && _suspended) {
      throw const AppError(ErrorCodes.meetSuspended);
    }
    if (feature != null && !meet.features.contains(feature)) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    if (needProfile && _mine?.status != MeetProfileStatus.active) {
      throw const AppError(ErrorCodes.meetProfileIncomplete);
    }
  }

  bool get _suspended {
    if (!meet.suspensions.containsKey(_uid)) return false;
    final until = meet.suspensions[_uid];
    return until == null || until.isAfter(_now);
  }

  DateTime? _restrictedUntil(MeetRestrictionScope scope) {
    final list = meet.restrictions[_uid] ?? const <MeetRestriction>[];
    return MeetState(v5: true, restrictions: list).restrictedUntil(scope, _now);
  }

  /// Whether [viewer] may see [target] at all (`meet_reachable`): not
  /// blocked either way, and the target not paused, held or gone.
  bool _reachable(String viewer, String target) {
    final t = meet.people[target];
    return t != null &&
        !meet.isBlockedPair(viewer, target) &&
        !t.paused &&
        !t.held &&
        !(meet.suspensions.containsKey(t.userId));
  }

  MeetPhotoRef? _photoRef(MeetOwnPhoto p, {bool full = true}) =>
      p.thumbPath == null
      ? null
      : MeetPhotoRef(
          photoId: p.id,
          path: full ? p.mediaPath : null,
          thumbPath: p.thumbPath!,
          w: full ? 1080 : null,
          h: full ? 1350 : null,
        );

  MeetCardLite _lite(MockMeetPerson p, {bool nearby = false}) {
    final first = p.approvedPhotos.firstOrNull;
    return MeetCardLite(
      profileId: p.profileId,
      firstName: p.firstName ?? '',
      age: p.age,
      verified: p.verified,
      photo: first == null ? null : _photoRef(first, full: false),
      distanceBand: nearby ? p.band : null,
      areaLabel: nearby ? p.areaLabel : null,
      active: nearby ? p.active : null,
    );
  }

  DiscoveryCard _card(MockMeetPerson p) {
    final viewer = _mine;
    final shared = <String>[
      for (final i in p.interests)
        if (viewer?.interests.contains(i) ?? false) i,
    ]..sort();
    final answered =
        viewer != null && meet.dailyAnswers.containsKey(viewer.profileId);
    final theirs = meet.dailyAnswers[p.profileId];
    final question = meet.dailyQuestion;
    return DiscoveryCard(
      profileId: p.profileId,
      firstName: p.firstName ?? '',
      age: p.age,
      gender: p.showGender ? p.gender : null,
      intent: p.intent,
      bio: p.bio,
      interests: p.interests,
      sharedInterests: shared,
      distanceBand: p.band,
      areaLabel: p.areaLabel,
      active: p.active,
      photos: <MeetPhotoRef>[for (final ph in p.approvedPhotos) ?_photoRef(ph)],
      prompts: <MeetPromptAnswer>[
        for (final pr in p.prompts)
          if (pr.moderation == 'clean')
            MeetPromptAnswer(key: pr.promptKey, answer: pr.answer),
      ],
      dailyAnswer: answered && theirs != null
          ? DailyAnswer(prompt: question.$2, answer: question.$3[theirs])
          : null,
      verified: p.verified,
      tags: <String>[
        if (p.verified) MeetCardTag.verified.wire,
        if (p.newHere) MeetCardTag.newHere.wire,
        if (p.popular) MeetCardTag.popular.wire,
      ],
      superInterestFromThem:
          viewer != null &&
          meet.swipes['${p.profileId}|${viewer.profileId}']?.kind ==
              LikeKind.superInterest,
    );
  }

  void _changed(String what) => meet.changes.add(what);

  /// What the inbox of requests holds, which is also what the badge counts.
  Iterable<MockMeetReach> _pendingRequestsTo(String me) => meet.reach.where(
    (r) =>
        r.to == me &&
        r.status == 'pending' &&
        r.expiresAt.isAfter(_now) &&
        _reachable(me, r.from),
  );

  /// The server's page size: more than a hundred is refused, not cut short.
  void _checkLimit(int limit) {
    if (limit < 1 || limit > 100) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
  }

  /// [read] at once and again on every Meet change: the mock's stand-in for
  /// a stream that re-reads on a broadcast.
  Stream<T> _watch<T>(Future<T> Function() read) {
    late final StreamController<T> controller;
    StreamSubscription<String>? sub;
    Future<void> emit() async {
      try {
        final value = await read();
        if (!controller.isClosed) controller.add(value);
      } on Object catch (error) {
        if (!controller.isClosed) controller.addError(error);
      }
    }

    controller = StreamController<T>(
      onListen: () {
        unawaited(emit());
        sub = meet.changes.stream.listen((_) => unawaited(emit()));
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  String _localDate() {
    final d = _now.toLocal();
    return '${d.year}-${d.month}-${d.day}';
  }

  int _bump(String key, int limit) {
    final k = '$key|${_localDate()}';
    final used = meet.signalsToday[k] ?? 0;
    if (used >= limit) throw const AppError(ErrorCodes.meetDailyLimit);
    meet.signalsToday[k] = used + 1;
    return limit - used - 1;
  }
}

class MockMeetAccessRepository extends _MockMeetRepo
    implements MeetAccessRepository {
  MockMeetAccessRepository(super.db, super.behavior);

  @override
  Future<MeetState> getState() async {
    await gate();
    if (!meet.v5) return MeetState.off;
    final mine = _mine;
    final me = mine?.profileId;
    final suspended = meet.suspensions.containsKey(_uid);
    return MeetState(
      v5: true,
      features: <String>[for (final f in meet.features) f.wire],
      eligibility: _eligibility,
      guidelines: MeetGuidelines(
        requiredVersion: meet.guidelinesVersion,
        acceptedVersion: meet.acceptedGuidelines[_uid],
        url: MockMeetDatabase.guidelinesUrl,
      ),
      profile: mine == null
          ? null
          : MeetProfileSummary(
              id: mine.profileId,
              status: mine.status,
              discoverable: mine.discoverable,
              paused: mine.paused,
              verified: mine.verified,
              held: mine.held,
              completeness: mine.completeness,
            ),
      restrictions: <MeetRestriction>[
        for (final r in meet.restrictions[_uid] ?? const <MeetRestriction>[])
          if (r.endsAt.isAfter(_now)) r,
      ],
      suspension: suspended
          ? MeetSuspension(endsAt: meet.suspensions[_uid])
          : null,
      unread: me == null
          ? const MeetUnread()
          : MeetUnread(
              chats: meet.conversations.values
                  .where(
                    (c) =>
                        c.has(me) &&
                        c.status == MeetConversationStatus.open &&
                        c.messages.any(
                          (m) =>
                              m.sender != me &&
                              m.id > (c.lastRead[me] ?? 0) &&
                              !m.removed,
                        ),
                  )
                  .length,
              likes: meet.likesSeen.contains(me) ? 0 : _likersOf(me).length,
              matches: meet.matches.values
                  .where(
                    (m) =>
                        (m.a == me || m.b == me) &&
                        m.status == MeetMatchStatus.pending &&
                        m.liveAt(_now),
                  )
                  .length,
              requests: _pendingRequestsTo(me).length,
            ),
    );
  }

  List<String> _likersOf(String me) => <String>[
    for (final e in meet.swipes.entries)
      if (e.key.endsWith('|$me') &&
          e.value.action == SwipeAction.like &&
          !meet.swipes.containsKey('$me|${e.key.split('|').first}'))
        e.key.split('|').first,
  ];

  @override
  Future<MeetCheckInResult> checkIn({
    required DateTime birthDate,
    required int guidelinesVersion,
    required String idempotencyKey,
  }) => idempotent(
    'meet_check_in',
    idempotencyKey,
    () async {
      await gate();
      if (!meet.v5) throw const AppError(ErrorCodes.featureUnavailable);
      final today = _now.toLocal();
      if (birthDate.isAfter(today)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      var age = today.year - birthDate.year;
      if (today.month < birthDate.month ||
          (today.month == birthDate.month && today.day < birthDate.day)) {
        age--;
      }
      if (age > 99) throw const AppError(ErrorCodes.invalidArgument);
      if (guidelinesVersion != meet.guidelinesVersion) {
        throw const AppError(ErrorCodes.meetGuidelinesOutdated);
      }
      switch (_eligibility) {
        case MeetEligibility.eligible:
          throw const AppError(ErrorCodes.meetAgeAlreadySet);
        case MeetEligibility.refused:
          // Whatever the date says now, and the 30 days do not start again.
          return const MeetCheckInResult(status: MeetCheckInStatus.refused);
        case MeetEligibility.unavailable:
          return const MeetCheckInResult(status: MeetCheckInStatus.unavailable);
        case MeetEligibility.none:
          break;
      }
      if (age < 18) {
        // Recorded, never the date, and answered rather than raised (D24).
        meet.eligibility[_uid] = MeetEligibility.refused;
        meet.refusedAt[_uid] = _now;
        return const MeetCheckInResult(status: MeetCheckInStatus.refused);
      }
      meet.eligibility[_uid] = MeetEligibility.eligible;
      meet.refusedAt.remove(_uid);
      meet.acceptedGuidelines[_uid] = guidelinesVersion;
      meet.ages[_uid] = age;
      return MeetCheckInResult(status: MeetCheckInStatus.eligible, age: age);
    },
    argsHash:
        '${(_now.difference(birthDate).inDays ~/ 365) >= 18}|$guidelinesVersion',
  );

  @override
  Future<void> acceptGuidelines({
    required int version,
    required String idempotencyKey,
  }) => idempotent('meet_accept_guidelines', idempotencyKey, () async {
    await gate();
    if (meet.eligibility[_uid] != MeetEligibility.eligible) {
      throw const AppError(ErrorCodes.meetEligibilityRequired);
    }
    if (version != meet.guidelinesVersion) {
      throw const AppError(ErrorCodes.meetGuidelinesOutdated);
    }
    meet.acceptedGuidelines[_uid] = version;
    return true;
  }, argsHash: '$version');
}

class MockMeetProfileRepository extends _MockMeetRepo
    implements MeetProfileRepository {
  MockMeetProfileRepository(super.db, super.behavior);

  static const List<String> _interests = <String>[
    'afrobeats',
    'music',
    'dancing',
    'karaoke',
    'cooking',
    'foodie',
    'coffee',
    'travel',
    'beach',
    'hiking',
    'nature',
    'fitness',
    'football',
    'basketball',
    'reading',
    'writing',
    'poetry',
    'movies',
    'nollywood',
    'series',
    'comedy',
    'gaming',
    'art',
    'photography',
    'fashion',
    'tech',
    'business',
    'faith',
    'volunteering',
    'pets',
  ];

  static const List<String> _prompts = <String>[
    'sunday',
    'green_flag',
    'red_flag',
    'perfect_weekend',
    'best_meal',
    'comfort_food',
    'travel_dream',
    'hidden_talent',
    'favourite_song',
    'first_date_idea',
    'makes_me_laugh',
    'proud_of',
    'never_without',
    'simple_pleasure',
    'learning_now',
    'dream_job',
    'unpopular_opinion',
    'together_we_could',
    'small_win',
    'best_advice',
  ];

  MockMeetPerson _ensureProfile() {
    final existing = _mine;
    if (existing != null) return existing;
    final id = meet.nextId('meet-p-$_uid');
    final created = MockMeetPerson(
      profileId: id,
      userId: _uid,
      firstName: null,
      age: meet.ages[_uid] ?? 18,
      intent: MeetIntent.open,
      interests: <String>[],
      band: DistanceBand.under5,
      areaLabel: null,
      active: ActivityBand.today,
      verified: false,
      newHere: true,
      bio: null,
      photos: const <MeetOwnPhoto>[],
      prompts: const <MeetOwnPrompt>[],
    )..discoverable = false;
    meet.people[id] = created;
    meet.profileOf[_uid] = id;
    return created;
  }

  MeetOwnProfile _own(MockMeetPerson p) => MeetOwnProfile(
    id: p.profileId,
    firstName: p.firstName,
    bio: p.bio,
    intent: p.intent,
    gender: p.gender,
    showGender: p.showGender,
    interests: p.interests,
    area: p.areaLabel == null
        ? null
        : MeetArea(label: p.areaLabel, cityCode: p.cityCode),
    status: p.status,
    discoverable: p.discoverable,
    paused: p.paused,
    verified: p.verified,
    held: p.held,
    textModeration: p.held ? 'held' : 'clean',
    completeness: p.completeness,
  );

  /// Profile text: a block raises and writes nothing (no strike); a hold is
  /// written and held for a person.
  bool _screenField(String? text, String surface) {
    if (text == null || text.trim().isEmpty) return false;
    final verdict = meet.filter.screen(text, surface: surface);
    if (verdict.blocked) {
      throw AppError(
        verdict.category == 'contact'
            ? ErrorCodes.meetContactNotAllowed
            : ErrorCodes.meetSolicitationNotAllowed,
      );
    }
    return verdict.held;
  }

  @override
  Future<MeetMyProfile> getMyProfile() async {
    await gate();
    _require();
    final p = _mine;
    return MeetMyProfile(
      profile: p == null ? null : _own(p),
      photos: <MeetOwnPhoto>[
        for (final ph in p?.photos ?? const <MeetOwnPhoto>[])
          if (ph.status != MeetPhotoStatus.removed) ph,
      ]..sort((a, b) => a.position.compareTo(b.position)),
      prompts: p?.prompts ?? const <MeetOwnPrompt>[],
      prefs: p?.prefs ?? const MeetDiscoveryPrefs(),
      privacy: p?.privacy ?? const MeetPrivacy(),
      catalogue: const MeetCatalogue(interests: _interests, prompts: _prompts),
    );
  }

  @override
  Future<MeetOwnProfile> saveProfile(
    MeetProfileDraft draft, {
    required String idempotencyKey,
  }) => idempotent(
    'meet_save_profile',
    idempotencyKey,
    () async {
      await gate();
      _require();
      final name = draft.firstName?.trim();
      if (name != null && (name.isEmpty || name.length > 30)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      if ((draft.bio?.length ?? 0) > 300 ||
          (draft.interests?.length ?? 0) > 8 ||
          (draft.interests?.any((i) => !_interests.contains(i)) ?? false)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final p = _ensureProfile();
      if (draft.gender != null &&
          !p.sensitiveConsent &&
          draft.sensitiveConsent != true) {
        throw const AppError(ErrorCodes.consentRequired);
      }
      final held =
          _screenField(name, 'first_name') | _screenField(draft.bio, 'bio');
      if (name != null) p.firstName = name;
      if (draft.bio != null)
        p.bio = draft.bio!.trim().isEmpty ? null : draft.bio;
      if (draft.intent != null) p.intent = draft.intent;
      if (draft.clearGender) p.gender = null;
      if (draft.gender != null) {
        p
          ..gender = draft.gender
          ..sensitiveConsent = true;
      }
      if (draft.showGender != null) p.showGender = draft.showGender!;
      if (draft.interests != null)
        p.interests = List<String>.of(draft.interests!);
      if (held) p.held = true;
      return _own(p);
    },
    argsHash:
        '${draft.firstName}|${draft.bio}|${draft.intent}|${draft.genderWire}|${draft.showGender}|${draft.interests}',
  );

  @override
  Future<void> giveLocationConsent({required String idempotencyKey}) =>
      idempotent('record_consent', idempotencyKey, () async {
        await gate();
        meet.locationConsent.add(_uid);
        return true;
      }, argsHash: 'location');

  @override
  Future<MeetAreaResult> setArea({
    required double lat,
    required double lng,
    required String idempotencyKey,
  }) => idempotent('meet_set_area', idempotencyKey, () async {
    await gate();
    _require();
    if (lat < 4 || lat > 14 || lng < 2.5 || lng > 15) {
      // Outside the caller's country (the mock knows Nigeria only).
      throw const AppError(ErrorCodes.locationUnavailable);
    }
    final p = _ensureProfile();
    // `meet_set_area` refuses without a `location` consent on record.
    if (!meet.locationConsent.contains(_uid)) {
      throw const AppError(ErrorCodes.consentRequired);
    }
    // Free to correct until the profile is live, then once every 6 hours.
    final setAt = p.areaSetAt;
    if (p.status == MeetProfileStatus.active &&
        setAt != null &&
        setAt.isAfter(_now.subtract(const Duration(hours: 6)))) {
      throw const AppError(ErrorCodes.meetRateLimited);
    }
    p
      ..areaLabel = lat > 6.3 && lat < 6.8 && lng > 3.0 && lng < 3.7
          ? 'Lekki, Lagos'
          : 'Abuja, FCT'
      ..cityCode = 'LOS'
      ..areaSetAt = _now;
    return MeetAreaResult(areaLabel: p.areaLabel, cityCode: p.cityCode);
  }, argsHash: '${lat.toStringAsFixed(1)}|${lng.toStringAsFixed(1)}');

  @override
  Future<void> setDiscoveryPrefs(
    MeetDiscoveryPrefs prefs, {
    required bool sensitiveConsent,
    required String idempotencyKey,
  }) => idempotent('meet_set_discovery_prefs', idempotencyKey, () async {
    await gate();
    _require();
    if (prefs.ageMin < 18 ||
        prefs.ageMax > 99 ||
        prefs.ageMin > prefs.ageMax ||
        !kMeetMaxBandKm.contains(prefs.maxBandKm)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final p = _ensureProfile();
    if (prefs.seeking != Seeking.everyone &&
        !sensitiveConsent &&
        !p.sensitiveConsent) {
      throw const AppError(ErrorCodes.consentRequired);
    }
    if (prefs.seeking != Seeking.everyone) p.sensitiveConsent = true;
    p.prefs = prefs;
    return true;
  }, argsHash: '$prefs');

  @override
  Future<MeetPhotoSubmission> submitPhoto({
    required String inboxPath,
    required String thumbInboxPath,
    required int position,
    required String idempotencyKey,
  }) => idempotent('meet_submit_photo', idempotencyKey, () async {
    await gate();
    _require();
    if (position < 0 || position >= _meetPhotosMax) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    if (!db.uploadedObjects.containsKey(inboxPath) ||
        !db.uploadedObjects.containsKey(thumbInboxPath) ||
        !inboxPath.startsWith('$_uid/')) {
      throw const AppError(ErrorCodes.uploadNotFound);
    }
    final p = _ensureProfile();
    final live = p.photos.where(
      (ph) => const <MeetPhotoStatus>{
        MeetPhotoStatus.processing,
        MeetPhotoStatus.pendingReview,
        MeetPhotoStatus.approved,
      }.contains(ph.status),
    );
    if (live.length >= _meetPhotosMax ||
        live.any((ph) => ph.position == position)) {
      throw const AppError(ErrorCodes.meetPhotoLimit);
    }
    p.photos.removeWhere(
      (ph) =>
          ph.position == position &&
          (ph.status == MeetPhotoStatus.rejected ||
              ph.status == MeetPhotoStatus.failed),
    );
    final id = meet.nextId('meet-ph');
    // The mock's worker and reviewer are instant: stored, then waiting for
    // a person. Tests approve with [MockMeetDatabase] directly.
    p.photos.add(
      MeetOwnPhoto(
        id: id,
        position: position,
        status: MeetPhotoStatus.pendingReview,
        mediaPath: '${p.profileId}/p/$id.jpg',
        thumbPath: '${p.profileId}/pt/$id.jpg',
      ),
    );
    return MeetPhotoSubmission(photoId: id, status: MeetPhotoStatus.processing);
  }, argsHash: '$inboxPath|$thumbInboxPath|$position');

  @override
  Future<void> removePhoto(String photoId, {required String idempotencyKey}) =>
      idempotent('meet_remove_photo', idempotencyKey, () async {
        await gate();
        final p = _me;
        final i = p.photos.indexWhere(
          (ph) => ph.id == photoId && ph.status != MeetPhotoStatus.removed,
        );
        if (i < 0) throw const AppError(ErrorCodes.meetPhotoNotFound);
        p.photos[i] = p.photos[i].copyWith(status: MeetPhotoStatus.removed);
        if (p.approvedPhotos.isEmpty) p.discoverable = false;
        return true;
      }, argsHash: photoId);

  @override
  Future<void> reorderPhotos(
    List<String> photoIds, {
    required String idempotencyKey,
  }) => idempotent('meet_reorder_photos', idempotencyKey, () async {
    await gate();
    _require();
    final p = _me;
    final live = p.photos.where((ph) => ph.status != MeetPhotoStatus.removed);
    if (photoIds.toSet().length != photoIds.length ||
        photoIds.length != live.length) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    for (var i = 0; i < photoIds.length; i++) {
      final j = p.photos.indexWhere((ph) => ph.id == photoIds[i]);
      if (j < 0) throw const AppError(ErrorCodes.meetPhotoNotFound);
      p.photos[j] = p.photos[j].copyWith(position: i);
    }
    return true;
  }, argsHash: photoIds.join(','));

  @override
  Future<String> savePrompt({
    required String promptKey,
    required String answer,
    required int position,
    required String idempotencyKey,
  }) => idempotent('meet_save_prompt', idempotencyKey, () async {
    await gate();
    _require();
    if (!_prompts.contains(promptKey) ||
        answer.trim().isEmpty ||
        answer.length > 150 ||
        position < 0 ||
        position > 2) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final held = _screenField(answer, 'prompt');
    final p = _ensureProfile();
    p.prompts.removeWhere((pr) => pr.position == position);
    final id = meet.nextId('meet-pr');
    p.prompts.add(
      MeetOwnPrompt(
        id: id,
        promptKey: promptKey,
        answer: answer.trim(),
        position: position,
        moderation: held ? 'held' : 'clean',
      ),
    );
    return id;
  }, argsHash: '$promptKey|$answer|$position');

  @override
  Future<void> removePrompt(
    String promptId, {
    required String idempotencyKey,
  }) => idempotent('meet_remove_prompt', idempotencyKey, () async {
    await gate();
    _me.prompts.removeWhere((pr) => pr.id == promptId);
    return true;
  }, argsHash: promptId);

  @override
  Future<void> setDiscoverable(
    bool discoverable, {
    required String idempotencyKey,
  }) => idempotent('meet_set_discoverable', idempotencyKey, () async {
    await gate();
    final p = _me;
    if (discoverable) {
      _require();
      if (p.status != MeetProfileStatus.active) {
        throw const AppError(ErrorCodes.meetProfileIncomplete);
      }
    }
    p.discoverable = discoverable;
    return true;
  }, argsHash: '$discoverable');

  @override
  Future<void> setPaused(bool paused, {required String idempotencyKey}) =>
      idempotent('meet_pause', idempotencyKey, () async {
        await gate();
        if (!paused) _require();
        _me.paused = paused;
        return true;
      }, argsHash: '$paused');

  @override
  Future<MeetPrivacy> setPrivacy(
    MeetPrivacy privacy, {
    required String idempotencyKey,
  }) => idempotent('meet_set_privacy', idempotencyKey, () async {
    await gate();
    final p = _me
      ..privacy = privacy
      ..showGender = privacy.showGender;
    return p.privacy;
  }, argsHash: '$privacy');

  @override
  Future<void> deleteMeetProfile({required String idempotencyKey}) =>
      idempotent('meet_delete_profile', idempotencyKey, () async {
        await gate();
        final p = _mine;
        if (p == null) return true;
        final me = p.profileId;
        meet.people.remove(me);
        meet.profileOf.remove(_uid);
        meet.swipes.removeWhere((k, _) => k.split('|').contains(me));
        for (final m in meet.matches.values) {
          if (m.a == me || m.b == me) m.closed = true;
        }
        for (final c in meet.conversations.values) {
          if (c.has(me)) c.status = MeetConversationStatus.closed;
        }
        meet.statuses.removeWhere((s) => s.profileId == me);
        meet.dailySets.remove(me);
        _changed('erased');
        // The eligibility stays: the birth date is set once.
        return true;
      });

  @override
  Future<DiscoveryCard> getProfile(String profileId) async {
    await gate();
    _require(needProfile: true);
    final me = _me.profileId;
    final p = meet.people[profileId];
    if (p == null ||
        profileId == me ||
        !_reachable(me, profileId) ||
        p.status != MeetProfileStatus.active) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    meet.viewsToday[profileId] = (meet.viewsToday[profileId] ?? 0) + 1;
    return _card(p);
  }
}

class MockMeetDiscoveryRepository extends _MockMeetRepo
    implements MeetDiscoveryRepository {
  MockMeetDiscoveryRepository(super.db, super.behavior);

  bool _inPool(MockMeetPerson me, MockMeetPerson p) =>
      p.profileId != me.profileId &&
      p.visible &&
      _reachable(me.profileId, p.profileId) &&
      p.age >= me.prefs.ageMin &&
      p.age <= me.prefs.ageMax &&
      !meet.swipes.containsKey('${me.profileId}|${p.profileId}') &&
      !meet.matches.values.any(
        (m) =>
            !m.closed &&
            ((m.a == me.profileId && m.b == p.profileId) ||
                (m.b == me.profileId && m.a == p.profileId)),
      );

  @override
  Future<List<DiscoveryCard>> dailySet() async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    final me = _me;
    final ids = meet.dailySets.putIfAbsent(
      me.profileId,
      () => <String>[
        for (final p in meet.people.values)
          if (_inPool(me, p)) p.profileId,
      ],
    );
    return <DiscoveryCard>[
      for (final id in ids)
        if (meet.people[id] != null &&
            !meet.swipes.containsKey('${me.profileId}|$id') &&
            _reachable(me.profileId, id))
          _card(meet.people[id]!),
    ];
  }

  @override
  Future<NearbyPage> nearby({DistanceBand? band, int limit = 24}) async {
    await gate();
    _require(feature: MeetFeature.nearby, needProfile: true);
    if (limit < 1 || limit > 50)
      throw const AppError(ErrorCodes.invalidArgument);
    final me = _me;
    final seen = meet.nearbySeen.putIfAbsent(me.profileId, () => <String>{});
    if (seen.length >= meet.nearbyMaxPerDay) {
      final t = _now.toLocal();
      return NearbyPage(
        cards: const <MeetCardLite>[],
        refreshesAt: DateTime(t.year, t.month, t.day + 1).toUtc(),
      );
    }
    final pool =
        <MockMeetPerson>[
          for (final p in meet.people.values)
            if (p.profileId != me.profileId &&
                p.visible &&
                p.active != null &&
                _reachable(me.profileId, p.profileId) &&
                !seen.contains(p.profileId) &&
                (band == null || p.band == band))
              p,
        ]..sort((a, b) {
          final byBand = a.band.index.compareTo(b.band.index);
          if (byBand != 0) return byBand;
          // Ordered by activity within a band, never by distance.
          return (a.active?.index ?? 9).compareTo(b.active?.index ?? 9);
        });
    final page = pool.take(limit).toList();
    seen.addAll(page.map((p) => p.profileId));
    return NearbyPage(
      cards: <MeetCardLite>[for (final p in page) _lite(p, nearby: true)],
    );
  }

  @override
  Future<SwipeResult> swipe({
    required String profileId,
    required SwipeAction action,
    LikeKind likeKind = LikeKind.like,
    required String idempotencyKey,
  }) => idempotent('meet_swipe', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.discovery, needProfile: true);
    final me = _me.profileId;
    final target = meet.people[profileId];
    if (target == null || profileId == me || !_reachable(me, profileId)) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    if (action == SwipeAction.like) {
      if (_restrictedUntil(MeetRestrictionScope.likes) != null) {
        throw const AppError(ErrorCodes.meetRestricted);
      }
      _bump(
        '$me|${likeKind.wire}',
        likeKind == LikeKind.superInterest
            ? _meetSuperInterestsPerDay
            : meet.likesPerDay,
      );
    }
    meet.swipes['$me|$profileId'] = MockMeetSwipe(
      action: action,
      kind: likeKind,
      at: _now,
    );
    if (action == SwipeAction.pass) meet.lastPass[me] = profileId;
    final back = meet.swipes['$profileId|$me'];
    if (action == SwipeAction.like && back?.action == SwipeAction.like) {
      final matchId = meet.nextId('meet-m');
      final convId = meet.nextId('meet-c');
      final expires = _now.add(_meetMatchWindow);
      meet.matches[matchId] = MockMeetMatch(
        id: matchId,
        a: me,
        b: profileId,
        status: MeetMatchStatus.pending,
        matchedAt: _now,
        expiresAt: expires,
        conversationId: convId,
      );
      meet.conversations[convId] = MockMeetConversation(
        id: convId,
        a: me,
        b: profileId,
        matchId: matchId,
        openedAt: _now,
      );
      _changed('match');
      return SwipeResult(
        matched: true,
        matchId: matchId,
        conversationId: convId,
        expiresAt: expires,
      );
    }
    return const SwipeResult(matched: false);
  }, argsHash: '$profileId|${action.wire}|${likeKind.wire}');

  @override
  Future<SignalResult> sendSignal({
    required String profileId,
    required SignalKind kind,
    required String idempotencyKey,
  }) => idempotent('meet_send_signal', idempotencyKey, () async {
    await gate();
    _require(needProfile: true);
    final me = _me.profileId;
    if (meet.people[profileId] == null || !_reachable(me, profileId)) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    if (kind == SignalKind.poke &&
        !meet.matches.values.any(
          (m) =>
              !m.closed && (m.a == me || m.b == me) && m.other(me) == profileId,
        )) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    if (_restrictedUntil(MeetRestrictionScope.likes) != null) {
      throw const AppError(ErrorCodes.meetRestricted);
    }
    final remaining = _bump(
      '$me|${kind.wire}',
      kind == SignalKind.wink ? meet.winksPerDay : _meetPokesPerDay,
    );
    meet.signals.add((me, profileId, kind));
    return SignalResult(remaining: remaining);
  }, argsHash: '$profileId|${kind.wire}');

  @override
  Future<LikesSummary> likesSummary() async {
    await gate();
    _require(needProfile: true);
    final me = _me.profileId;
    final likers = <String>[
      for (final e in meet.swipes.entries)
        if (e.key.endsWith('|$me') && e.value.action == SwipeAction.like)
          e.key.split('|').first,
    ].where((id) => !meet.swipes.containsKey('$me|$id') && _reachable(me, id));
    meet.likesSeen.add(me);
    return LikesSummary(
      likesCount: likers.length,
      superInterests: <MeetCardLite>[
        for (final id in likers)
          if (meet.swipes['$id|$me']?.kind == LikeKind.superInterest)
            _lite(meet.people[id]!),
      ],
      winks: <MeetCardLite>[
        for (final s in meet.signals)
          if (s.$2 == me && s.$3 == SignalKind.wink && _reachable(me, s.$1))
            _lite(meet.people[s.$1]!),
      ],
      viewsToday: meet.viewsToday[me] ?? 0,
    );
  }
}

class MockMeetMatchRepository extends _MockMeetRepo
    implements MeetMatchRepository {
  MockMeetMatchRepository(super.db, super.behavior);

  @override
  Future<List<MeetMatch>> matches() async {
    await gate();
    _require();
    final me = _mine?.profileId;
    if (me == null) return const <MeetMatch>[];
    final live =
        meet.matches.values
            .where(
              (m) =>
                  (m.a == me || m.b == me) &&
                  m.liveAt(_now) &&
                  _reachable(me, m.other(me)),
            )
            .toList()
          ..sort((x, y) {
            final pending =
                (y.status == MeetMatchStatus.pending ? 1 : 0) -
                (x.status == MeetMatchStatus.pending ? 1 : 0);
            return pending != 0 ? pending : x.expiresAt.compareTo(y.expiresAt);
          });
    return <MeetMatch>[
      for (final m in live)
        MeetMatch(
          matchId: m.id,
          conversationId: m.conversationId,
          profile: _lite(meet.people[m.other(me)]!),
          status: m.status,
          expiresAt: m.expiresAt,
          engaged: m.status == MeetMatchStatus.active,
        ),
    ];
  }

  @override
  Future<void> unmatch(String matchId, {required String idempotencyKey}) =>
      idempotent('meet_unmatch', idempotencyKey, () async {
        await gate();
        _require(safety: true);
        final me = _me.profileId;
        final m = meet.matches[matchId];
        if (m == null || m.closed || (m.a != me && m.b != me)) {
          throw const AppError(ErrorCodes.meetMatchNotFound);
        }
        m.closed = true;
        meet.conversations[m.conversationId]?.status =
            MeetConversationStatus.closed;
        // Both swipes become permanent passes: the pair never meets again.
        meet.swipes['${m.a}|${m.b}'] = MockMeetSwipe(
          action: SwipeAction.pass,
          kind: LikeKind.like,
          at: _now,
        );
        meet.swipes['${m.b}|${m.a}'] = MockMeetSwipe(
          action: SwipeAction.pass,
          kind: LikeKind.like,
          at: _now,
        );
        _changed('unmatch');
        return true;
      }, argsHash: matchId);
}

class MockMeetChatRepository extends _MockMeetRepo
    implements MeetChatRepository {
  MockMeetChatRepository(super.db, super.behavior);

  MockMeetConversation _conversation(String id) {
    final me = _me.profileId;
    final c = meet.conversations[id];
    if (c == null || !c.has(me) || !_reachable(me, c.other(me))) {
      throw const AppError(ErrorCodes.meetConversationNotFound);
    }
    return c;
  }

  bool _open(MockMeetConversation c) {
    if (c.status != MeetConversationStatus.open) return false;
    final m = c.matchId == null ? null : meet.matches[c.matchId];
    return m == null || m.liveAt(_now);
  }

  @override
  Future<List<MeetConversation>> conversations({
    DateTime? before,
    int limit = 30,
  }) async {
    await gate();
    _require(feature: MeetFeature.chat);
    _checkLimit(limit);
    final me = _mine?.profileId;
    if (me == null) return const <MeetConversation>[];
    DateTime activity(MockMeetConversation c) =>
        c.messages.isEmpty ? c.openedAt : c.messages.last.at;
    final open =
        meet.conversations.values
            .where(
              (c) =>
                  c.has(me) &&
                  _open(c) &&
                  _reachable(me, c.other(me)) &&
                  (before == null || activity(c).isBefore(before)),
            )
            .toList()
          ..sort((a, b) => activity(b).compareTo(activity(a)));
    return <MeetConversation>[
      for (final c in open.take(limit))
        MeetConversation(
          conversationId: c.id,
          profile: _lite(meet.people[c.other(me)]!),
          status: c.status,
          lastMessage: c.messages.isEmpty
              ? null
              : MeetLastMessage(
                  id: c.messages.last.id,
                  fromMe: c.messages.last.sender == me,
                  kind: c.messages.last.kind,
                  preview:
                      c.messages.last.removed ||
                          c.messages.last.kind == MeetMessageKind.game
                      ? null
                      : _preview(c.messages.last.body),
                  at: c.messages.last.at,
                ),
          unread: c.messages
              .where(
                (m) =>
                    m.sender != me &&
                    m.id > (c.lastRead[me] ?? 0) &&
                    !m.removed,
              )
              .length,
          matchExpiresAt: () {
            final m = c.matchId == null ? null : meet.matches[c.matchId];
            return m?.status == MeetMatchStatus.pending ? m!.expiresAt : null;
          }(),
        ),
    ];
  }

  static String? _preview(String? body) =>
      body == null ? null : (body.length > 80 ? body.substring(0, 80) : body);

  @override
  Stream<List<MeetConversation>> watchConversations({int limit = 30}) =>
      _watch(() => newestMeetConversations(this, limit));

  @override
  Future<MeetMessagePage> messages(
    String conversationId, {
    int? beforeId,
    int limit = kMeetMessagePage,
  }) async {
    await gate();
    _require(feature: MeetFeature.chat);
    _checkLimit(limit);
    final me = _me.profileId;
    final c = _conversation(conversationId);
    final peer = meet.people[c.other(me)];
    final rows = c.messages
        .where((m) => beforeId == null || m.id < beforeId)
        .toList()
        .reversed
        .take(limit)
        .toList();
    return MeetMessagePage(
      messages: <MeetMessage>[
        for (final m in rows)
          MeetMessage(
            id: m.id,
            fromMe: m.sender == me,
            kind: m.kind,
            body: m.removed ? null : m.body,
            payload: m.removed ? const <String, dynamic>{} : m.payload,
            reactions: m.removed
                ? const <MeetReaction>[]
                : <MeetReaction>[
                    for (final r in m.reactions.entries)
                      MeetReaction(emoji: r.value, fromMe: r.key == me),
                  ],
            createdAt: m.at,
            removed: m.removed,
          ),
      ],
      peerLastReadId: (peer?.privacy.readReceipts ?? false)
          ? c.lastRead[c.other(me)]
          : null,
    );
  }

  @override
  Stream<MeetMessagePage> watchMessages(String conversationId) =>
      _watch(() => messages(conversationId));

  @override
  Future<MeetSendResult> sendMessage({
    required String conversationId,
    required String body,
    MeetMessageKind kind = MeetMessageKind.text,
    required String idempotencyKey,
  }) => idempotent('meet_send_message', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.chat, needProfile: true);
    final text = body.trim();
    if (text.isEmpty ||
        text.length > 1000 ||
        (kind != MeetMessageKind.text && kind != MeetMessageKind.emoji)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final me = _me.profileId;
    final c = _conversation(conversationId);
    if (!_open(c)) throw const AppError(ErrorCodes.meetConversationClosed);

    // 1. The contact filter, before anything else: a block is returned with
    //    its strike kept (D24), never delivered.
    final verdict = meet.filter.screen(
      text,
      surface: 'message',
      conversationId: c.id,
      sender: me,
      now: _now,
    );
    if (verdict.blocked) {
      final strikes = (meet.strikes[_uid] ??= <DateTime>[])
        ..add(_now)
        ..removeWhere((t) => _now.difference(t) > const Duration(hours: 24));
      DateTime? until;
      if (strikes.length >= 3) {
        until = _now.add(const Duration(hours: 24));
        (meet.restrictions[_uid] ??= <MeetRestriction>[]).addAll(
          <MeetRestriction>[
            MeetRestriction(
              scope: MeetRestrictionScope.messages,
              endsAt: until,
            ),
            MeetRestriction(
              scope: MeetRestrictionScope.newConversations,
              endsAt: until,
            ),
          ],
        );
      }
      return MeetSendResult(
        status: MeetSendStatus.blocked,
        reason: verdict.category,
        restrictedUntil: until,
      );
    }
    // 2. The restriction.
    if (_restrictedUntil(MeetRestrictionScope.messages) != null) {
      throw const AppError(ErrorCodes.meetRestricted);
    }
    final message = MockMeetMessage(
      id: ++meet.messageSeq,
      sender: me,
      kind: kind,
      body: text,
      at: _now,
    );
    c.messages.add(message);
    c.lastRead[me] = message.id;
    // The first message engages the match: the timer stops.
    final m = c.matchId == null ? null : meet.matches[c.matchId];
    if (m != null && m.status == MeetMatchStatus.pending) {
      m.status = MeetMatchStatus.active;
    }
    _changed('message');
    return MeetSendResult(
      status: MeetSendStatus.sent,
      messageId: message.id,
      reason: verdict.category == 'platform' ? 'platform' : null,
    );
  }, argsHash: '$conversationId|$body|${kind.name}');

  @override
  Future<void> markRead(String conversationId, int lastMessageId) async {
    await gate();
    final me = _me.profileId;
    final c = _conversation(conversationId);
    final current = c.lastRead[me] ?? 0;
    if (lastMessageId > current) {
      c.lastRead[me] = lastMessageId;
      _changed('read');
    }
  }

  @override
  Future<void> reactToMessage({
    required String conversationId,
    required int messageId,
    String? emoji,
    required String idempotencyKey,
  }) => idempotent('meet_react_to_message', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.chat);
    final normalised = emoji == '\u{2764}' ? '\u{2764}\u{FE0F}' : emoji;
    if (normalised != null && !kMeetReactionEmoji.contains(normalised)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final me = _me.profileId;
    final c = _conversation(conversationId);
    if (!_open(c)) throw const AppError(ErrorCodes.meetConversationClosed);
    final m = c.messages
        .where((x) => x.id == messageId && !x.removed)
        .firstOrNull;
    if (m == null) throw const AppError(ErrorCodes.invalidArgument);
    if (normalised == null) {
      m.reactions.remove(me);
    } else {
      m.reactions[me] = normalised;
    }
    _changed('reaction');
    return true;
  }, argsHash: '$conversationId|$messageId|$emoji');

  @override
  Future<void> sendTyping(
    String conversationId, {
    required String profileId,
  }) async {
    meet.typing.add((
      conversationId,
      MeetTyping(profileId: profileId, at: _now),
    ));
  }

  @override
  Stream<MeetTyping> watchTyping(
    String conversationId, {
    required String peerProfileId,
  }) => meet.typing.stream
      .where((e) => e.$1 == conversationId && e.$2.profileId == peerProfileId)
      .map((e) => e.$2);
}

class MockMeetStatusRepository extends _MockMeetRepo
    implements MeetStatusRepository {
  MockMeetStatusRepository(super.db, super.behavior);

  bool _inAudience(String viewer, MockMeetStatus s) {
    if (!_reachable(viewer, s.profileId)) return false;
    final matched = meet.matches.values.any(
      (m) =>
          !m.closed &&
          m.liveAt(_now) &&
          ((m.a == viewer && m.b == s.profileId) ||
              (m.b == viewer && m.a == s.profileId)),
    );
    if (matched) return true;
    return s.audience == StatusAudience.matchesAndAdmirers &&
        meet.swipes['$viewer|${s.profileId}']?.action == SwipeAction.like &&
        meet.swipes['${s.profileId}|$viewer']?.action != SwipeAction.pass;
  }

  MeetStatusItem _item(MockMeetStatus s, String viewer) {
    final own = s.profileId == viewer;
    return MeetStatusItem(
      id: s.id,
      kind: s.kind,
      body: s.body,
      backgroundKey: s.backgroundKey,
      expiresAt: s.expiresAt,
      seen: own || s.viewers.contains(viewer),
      state: own ? s.state : null,
      audience: own ? s.audience : null,
      viewCount: own ? s.viewers.length : null,
    );
  }

  @override
  Future<List<StatusRingEntry>> ring() async {
    await gate();
    _require(feature: MeetFeature.statuses);
    final me = _mine;
    if (me == null) return const <StatusRingEntry>[];
    final live = meet.statuses.where((s) => s.expiresAt.isAfter(_now)).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final own = live
        .where(
          (s) =>
              s.profileId == me.profileId &&
              s.state != StatusState.removed &&
              s.state != StatusState.expired,
        )
        .toList();
    final byPoster = <String, List<MockMeetStatus>>{};
    for (final s in live) {
      if (s.profileId == me.profileId || s.state != StatusState.live) continue;
      if (!_inAudience(me.profileId, s)) continue;
      (byPoster[s.profileId] ??= <MockMeetStatus>[]).add(s);
    }
    final others = <StatusRingEntry>[
      for (final e in byPoster.entries)
        StatusRingEntry(
          profile: _lite(meet.people[e.key]!),
          isMe: false,
          statuses: <MeetStatusItem>[
            for (final s in e.value) _item(s, me.profileId),
          ],
        ),
    ]..sort((a, b) => (a.allSeen ? 1 : 0).compareTo(b.allSeen ? 1 : 0));
    return <StatusRingEntry>[
      if (own.isNotEmpty)
        StatusRingEntry(
          profile: _lite(me),
          isMe: true,
          statuses: <MeetStatusItem>[
            for (final s in own) _item(s, me.profileId),
          ],
        ),
      ...others,
    ];
  }

  @override
  Future<MeetStatusPostResult> post(
    MeetStatusDraft draft, {
    required String idempotencyKey,
  }) => idempotent(
    'meet_post_status',
    idempotencyKey,
    () async {
      await gate();
      _require(feature: MeetFeature.statuses, needProfile: true);
      final me = _me;
      if (draft.kind == StatusKind.photo) {
        if (!me.verified) {
          throw const AppError(ErrorCodes.meetVerificationRequired);
        }
        if (!meet.features.contains(MeetFeature.photoVerification)) {
          throw const AppError(ErrorCodes.featureUnavailable);
        }
      } else if ((draft.body ?? '').trim().isEmpty ||
          draft.body!.length > 200 ||
          !kStatusBackgrounds.contains(draft.backgroundKey)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      if (_restrictedUntil(MeetRestrictionScope.statuses) != null) {
        throw const AppError(ErrorCodes.meetRestricted);
      }
      final today = meet.statuses
          .where(
            (s) =>
                s.profileId == me.profileId &&
                _now.difference(s.createdAt) < const Duration(hours: 24),
          )
          .length;
      if (today >= _meetStatusesPerDay) {
        throw const AppError(ErrorCodes.meetStatusLimit);
      }
      var held = false;
      final body = draft.body;
      if (body != null && body.trim().isNotEmpty) {
        final verdict = meet.filter.screen(body, surface: 'status');
        if (verdict.blocked) {
          throw AppError(
            verdict.category == 'contact'
                ? ErrorCodes.meetContactNotAllowed
                : ErrorCodes.meetSolicitationNotAllowed,
          );
        }
        held = verdict.held;
      }
      final state = draft.kind == StatusKind.photo
          ? StatusState.processing
          : (held ? StatusState.pendingReview : StatusState.live);
      final status = MockMeetStatus(
        id: meet.nextId('meet-s'),
        profileId: me.profileId,
        kind: draft.kind,
        body: body,
        backgroundKey: draft.backgroundKey,
        createdAt: _now,
        audience: draft.audience,
        state: state,
      );
      meet.statuses.add(status);
      return MeetStatusPostResult(statusId: status.id, state: state);
    },
    argsHash:
        '${draft.kind.wire}|${draft.body}|${draft.backgroundKey}|${draft.inboxPath}|${draft.audience.wire}',
  );

  @override
  Future<void> delete(String statusId, {required String idempotencyKey}) =>
      idempotent('meet_delete_status', idempotencyKey, () async {
        await gate();
        final me = _me.profileId;
        final s = meet.statuses
            .where((x) => x.id == statusId && x.profileId == me)
            .firstOrNull;
        if (s == null) throw const AppError(ErrorCodes.meetStatusNotFound);
        s.state = StatusState.removed;
        return true;
      }, argsHash: statusId);

  @override
  Future<void> view(String statusId) async {
    await gate();
    final me = _me.profileId;
    final s = meet.statuses.where((x) => x.id == statusId).firstOrNull;
    if (s == null ||
        s.state != StatusState.live ||
        !s.expiresAt.isAfter(_now) ||
        (s.profileId != me && !_inAudience(me, s))) {
      throw const AppError(ErrorCodes.meetStatusNotFound);
    }
    if (s.profileId != me && s.viewers.add(me)) s.viewedAt[me] = _now;
  }

  @override
  Future<List<MeetStatusViewer>> viewers(String statusId) async {
    await gate();
    final me = _me.profileId;
    final s = meet.statuses
        .where((x) => x.id == statusId && x.profileId == me)
        .firstOrNull;
    if (s == null) throw const AppError(ErrorCodes.meetStatusNotFound);
    return <MeetStatusViewer>[
      for (final v in s.viewers)
        if (_reachable(me, v))
          MeetStatusViewer(
            profile: _lite(meet.people[v]!),
            viewedAt: s.viewedAt[v]!,
          ),
    ]..sort((a, b) => b.viewedAt.compareTo(a.viewedAt));
  }
}

class MockMeetGameRepository extends _MockMeetRepo
    implements MeetGameRepository {
  MockMeetGameRepository(super.db, super.behavior);

  static const Map<String, List<(String, List<String>?)>> _prompts =
      <String, List<(String, List<String>?)>>{
        'this_or_that': <(String, List<String>?)>[
          (
            'A day at the beach or a walk in the hills?',
            <String>['Beach', 'Hills'],
          ),
          ('Night owl or early bird?', <String>['Night owl', 'Early bird']),
          ('Movie night or live music?', <String>['Movie night', 'Live music']),
        ],
        'compatibility_quiz': <(String, List<String>?)>[
          (
            'Your ideal Saturday?',
            <String>['Out with friends', 'A quiet day in', 'Something new'],
          ),
        ],
        'light_truth_or_dare': <(String, List<String>?)>[
          ('What song do you know every word of?', null),
        ],
      };

  int _roundsToday() =>
      meet.signalsToday['${_me.profileId}|round|${_localDate()}'] ?? 0;

  @override
  Future<List<MeetGame>> catalogue() async {
    await gate();
    _require(feature: MeetFeature.games);
    final left = (_meetFreeRoundsPerDay - _roundsToday()).clamp(0, 99);
    return <MeetGame>[
      for (final key in _prompts.keys)
        MeetGame(
          key: key,
          available: left > 0,
          lockedReason: left > 0 ? null : 'daily_limit',
          freeRoundsLeft: left,
        ),
    ];
  }

  @override
  Future<GameRoundStart> start({
    required String conversationId,
    required String gameKey,
    required String idempotencyKey,
  }) => idempotent('meet_start_game', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.games, needProfile: true);
    if (!meet.features.contains(MeetFeature.chat)) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    final prompts = _prompts[gameKey];
    if (prompts == null) throw const AppError(ErrorCodes.invalidArgument);
    final me = _me.profileId;
    final c = meet.conversations[conversationId];
    if (c == null || !c.has(me) || !_reachable(me, c.other(me))) {
      throw const AppError(ErrorCodes.meetConversationNotFound);
    }
    final m = c.matchId == null ? null : meet.matches[c.matchId];
    if (c.status != MeetConversationStatus.open ||
        (m != null && !m.liveAt(_now))) {
      throw const AppError(ErrorCodes.meetConversationClosed);
    }
    if (_restrictedUntil(MeetRestrictionScope.messages) != null) {
      throw const AppError(ErrorCodes.meetRestricted);
    }
    _bump('$me|round', _meetFreeRoundsPerDay);
    final used = meet.rounds.values
        .where((r) => r.conversationId == conversationId)
        .map((r) => r.prompt)
        .toSet();
    final pick = prompts.firstWhere(
      (p) => !used.contains(p.$1),
      orElse: () => prompts.first,
    );
    final round = MockMeetRound(
      id: meet.nextId('meet-r'),
      conversationId: conversationId,
      gameKey: gameKey,
      prompt: pick.$1,
      options: pick.$2,
      startedBy: me,
      createdAt: _now,
    );
    meet.rounds[round.id] = round;
    final message = MockMeetMessage(
      id: ++meet.messageSeq,
      sender: me,
      kind: MeetMessageKind.game,
      payload: <String, dynamic>{'round_id': round.id},
      at: _now,
    );
    c.messages.add(message);
    if (m != null && m.status == MeetMatchStatus.pending) {
      m.status = MeetMatchStatus.active;
    }
    _changed('game');
    return GameRoundStart(
      roundId: round.id,
      gameKey: gameKey,
      prompt: round.prompt,
      options: round.options,
      messageId: message.id,
    );
  }, argsHash: '$conversationId|$gameKey');

  MockMeetRound _round(String roundId) {
    final me = _me.profileId;
    final r = meet.rounds[roundId];
    final c = r == null ? null : meet.conversations[r.conversationId];
    if (r == null || c == null || !c.has(me) || !_reachable(me, c.other(me))) {
      throw const AppError(ErrorCodes.meetRoundNotFound);
    }
    return r;
  }

  List<GameAnswer> _answers(MockMeetRound r, String me) => <GameAnswer>[
    for (final e
        in (r.answers.entries.toList()
          ..sort((a, b) => a.key == me ? -1 : (b.key == me ? 1 : 0))))
      GameAnswer(
        fromMe: e.key == me,
        choice: e.value.choice,
        label: e.value.choice == null ? null : r.options?[e.value.choice!],
        text: e.value.text,
      ),
  ];

  @override
  Future<GameAnswerResult> answer({
    required String roundId,
    required GameAnswerInput answer,
    required String idempotencyKey,
  }) => idempotent('meet_answer_game', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.games);
    if (!meet.features.contains(MeetFeature.chat)) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    final me = _me.profileId;
    final r = _round(roundId);
    final c = meet.conversations[r.conversationId]!;
    final m = c.matchId == null ? null : meet.matches[c.matchId];
    if (r.stateAt(_now) != GameRoundState.waiting ||
        r.answers.containsKey(me) ||
        c.status != MeetConversationStatus.open ||
        (m != null && !m.liveAt(_now))) {
      throw const AppError(ErrorCodes.meetRoundClosed);
    }
    final options = r.options;
    if (options != null) {
      final choice = answer.choice;
      if (choice == null || choice < 0 || choice >= options.length) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
    } else {
      final text = answer.text?.trim();
      if (text == null || text.isEmpty || text.length > 150) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      if (_restrictedUntil(MeetRestrictionScope.messages) != null) {
        throw const AppError(ErrorCodes.meetRestricted);
      }
      final verdict = meet.filter.screen(text, surface: 'game_answer');
      if (verdict.blocked) {
        throw AppError(
          verdict.category == 'contact'
              ? ErrorCodes.meetContactNotAllowed
              : ErrorCodes.meetSolicitationNotAllowed,
        );
      }
    }
    r.answers[me] = answer;
    _changed('game');
    final state = r.stateAt(_now);
    return GameAnswerResult(
      state: state,
      answers: state == GameRoundState.revealed ? _answers(r, me) : null,
    );
  }, argsHash: '$roundId|${answer.choice}|${answer.text}');

  @override
  Future<GameRound> round(String roundId) async {
    await gate();
    _require(feature: MeetFeature.games);
    final me = _me.profileId;
    final r = _round(roundId);
    final mine = r.answers[me];
    final state = r.stateAt(_now);
    return GameRound(
      roundId: r.id,
      conversationId: r.conversationId,
      gameKey: r.gameKey,
      prompt: r.prompt,
      options: r.options,
      state: state,
      expiresAt: r.expiresAt,
      startedByMe: r.startedBy == me,
      myAnswer: mine == null
          ? null
          : GameAnswer(
              fromMe: true,
              choice: mine.choice,
              label: mine.choice == null ? null : r.options?[mine.choice!],
              text: mine.text,
            ),
      peerAnswered: r.answers.keys.any((k) => k != me),
      answers: state == GameRoundState.revealed ? _answers(r, me) : null,
    );
  }

  /// Ends at the reveal or expiry, as the Supabase repository does.
  @override
  Stream<GameRound> watchRound(String roundId) =>
      _watch(() => round(roundId)).transform(
        StreamTransformer<GameRound, GameRound>.fromHandlers(
          handleData: (round, sink) {
            sink.add(round);
            if (round.state != GameRoundState.waiting) sink.close();
          },
        ),
      );

  @override
  Future<DailyQuestion?> dailyQuestion() async {
    await gate();
    _require(feature: MeetFeature.games);
    final me = _mine?.profileId;
    final q = meet.dailyQuestion;
    final mine = me == null ? null : meet.dailyAnswers[me];
    return DailyQuestion(
      day: _localDate(),
      prompt: q.$2,
      options: q.$3,
      myAnswer: mine == null
          ? null
          : DailyQuestionAnswer(choice: mine, label: q.$3[mine]),
      matchAnswers: mine == null || me == null
          ? const <MatchDailyAnswer>[]
          : <MatchDailyAnswer>[
              for (final m in meet.matches.values)
                if ((m.a == me || m.b == me) &&
                    m.liveAt(_now) &&
                    meet.dailyAnswers[m.other(me)] != null)
                  MatchDailyAnswer(
                    profile: _lite(meet.people[m.other(me)]!),
                    choice: meet.dailyAnswers[m.other(me)]!,
                    label: q.$3[meet.dailyAnswers[m.other(me)]!],
                  ),
            ],
    );
  }

  @override
  Future<void> answerDailyQuestion({
    required int choice,
    required String idempotencyKey,
  }) => idempotent('meet_answer_daily_question', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.games, needProfile: true);
    final me = _me.profileId;
    if (choice < 0 || choice >= meet.dailyQuestion.$3.length) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    if (meet.dailyAnswers.containsKey(me)) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    meet.dailyAnswers[me] = choice;
    return true;
  }, argsHash: '$choice');
}

class MockMeetSafetyRepository extends _MockMeetRepo
    implements MeetSafetyRepository {
  MockMeetSafetyRepository(super.db, super.behavior);

  void _block(String me, String other) {
    (meet.blocks[me] ??= <String, DateTime>{})[other] = _now;
    for (final m in meet.matches.values) {
      if ((m.a == me && m.b == other) || (m.b == me && m.a == other)) {
        m.closed = true;
        meet.conversations[m.conversationId]?.status =
            MeetConversationStatus.closed;
      }
    }
    _changed('block');
  }

  @override
  Future<MeetReportReceipt> report({
    required MeetSubjectKind subjectKind,
    String? subjectId,
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  }) => idempotent('meet_report', idempotencyKey, () async {
    await gate();
    // A child-safety concern that names nobody needs no Meet of one's own,
    // only Meet open here.
    if (subjectKind == MeetSubjectKind.none &&
        reason == MeetReportReason.childSafety) {
      if (!meet.v5) throw const AppError(ErrorCodes.featureUnavailable);
    } else {
      _require(safety: true);
    }
    if ((subjectKind == MeetSubjectKind.none) != (subjectId == null) ||
        (subjectKind == MeetSubjectKind.none &&
            reason != MeetReportReason.childSafety) ||
        (details?.length ?? 0) > 2000) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final me = _mine?.profileId;
    // The subject's owner, resolved here as the server does.
    String? subject;
    switch (subjectKind) {
      case MeetSubjectKind.profile:
        subject = subjectId;
      case MeetSubjectKind.photo:
        subject = meet.people.values
            .where((p) => p.photos.any((ph) => ph.id == subjectId))
            .firstOrNull
            ?.profileId;
      case MeetSubjectKind.status:
        subject = meet.statuses
            .where((s) => s.id == subjectId)
            .firstOrNull
            ?.profileId;
      case MeetSubjectKind.message:
        subject = meet.conversations.values
            .expand((c) => c.messages)
            .where((m) => '${m.id}' == subjectId)
            .firstOrNull
            ?.sender;
      case MeetSubjectKind.prompt:
      case MeetSubjectKind.gameAnswer:
        subject = null;
      case MeetSubjectKind.none:
        subject = null;
    }
    if (subjectKind == MeetSubjectKind.profile &&
        (subject == null || meet.people[subject] == null)) {
      throw const AppError(ErrorCodes.meetProfileNotFound);
    }
    final id = meet.nextId('meet-report');
    meet.reports.add(<String, Object?>{
      'id': id,
      'reporter': me,
      'subject_kind': subjectKind.wire,
      'subject_id': subjectId,
      'reason': reason.wire,
      'details': details,
    });
    if (subject != null && reason.childSafetyPriority) {
      // An immediate discovery hold (D16): reversible, not a sanction.
      meet.people[subject]?.held = true;
    }
    if (block && subject != null && me != null && subject != me) {
      _block(me, subject);
    }
    return MeetReportReceipt(
      reportId: id,
      blocked: block && subjectKind != MeetSubjectKind.none,
    );
  }, argsHash: '${subjectKind.wire}|$subjectId|${reason.wire}|$details|$block');

  @override
  Future<List<MeetEndedChat>> endedChats() async {
    await gate();
    _require(safety: true);
    final me = _mine?.profileId;
    if (me == null) return const <MeetEndedChat>[];
    final ended = <MeetEndedChat>[];
    for (final c in meet.conversations.values.where((c) => c.has(me))) {
      final peer = c.other(me);
      if (c.status == MeetConversationStatus.open && _reachable(me, peer)) {
        continue;
      }
      final last = c.messages
          .where((m) => m.sender == peer && !m.removed)
          .lastOrNull;
      // They never wrote: there is nothing of theirs in it to report.
      if (last == null) continue;
      ended.add(
        MeetEndedChat(
          conversationId: c.id,
          profileId: peer,
          firstName: meet.people[peer]?.firstName,
          // The demo does not keep when a chat ended.
          endedAt: last.at,
          messageId: last.id,
          preview: last.kind == MeetMessageKind.game
              ? null
              : MockMeetChatRepository._preview(last.body),
        ),
      );
    }
    return ended..sort((a, b) => b.endedAt.compareTo(a.endedAt));
  }

  @override
  Future<void> block(String profileId, {required String idempotencyKey}) =>
      idempotent('meet_block', idempotencyKey, () async {
        await gate();
        _require(safety: true);
        final me = _me.profileId;
        if (meet.people[profileId] == null || profileId == me) {
          throw const AppError(ErrorCodes.meetProfileNotFound);
        }
        _block(me, profileId);
        return true;
      }, argsHash: profileId);

  @override
  Future<void> unblock(String profileId, {required String idempotencyKey}) =>
      idempotent('meet_unblock', idempotencyKey, () async {
        await gate();
        _require(safety: true);
        final me = _me.profileId;
        if (meet.blocks[me]?.remove(profileId) == null) {
          throw const AppError(ErrorCodes.meetProfileNotFound);
        }
        // A match is never restored by an unblock.
        return true;
      }, argsHash: profileId);

  @override
  Future<List<BlockedProfile>> blockedProfiles() async {
    await gate();
    _require(safety: true);
    final me = _mine?.profileId;
    if (me == null) return const <BlockedProfile>[];
    return <BlockedProfile>[
      for (final e in (meet.blocks[me] ?? const <String, DateTime>{}).entries)
        BlockedProfile(
          profileId: e.key,
          firstName: meet.people[e.key]?.firstName,
          blockedAt: e.value,
        ),
    ];
  }

  @override
  Future<VerificationPose> verificationPose({required String idempotencyKey}) =>
      idempotent('meet_verification_pose', idempotencyKey, () async {
        await gate();
        _require(feature: MeetFeature.photoVerification, needProfile: true);
        if (!meet.biometricConsent.contains(_uid)) {
          throw const AppError(ErrorCodes.consentRequired);
        }
        final waiting = meet.poses[_uid];
        if (waiting != null &&
            waiting.status == VerificationPoseStatus.submitted) {
          return waiting.copyWith(expiresAt: null);
        }
        final times = meet.poseTimes.putIfAbsent(_uid, () => <DateTime>[]);
        final dayAgo = _now.subtract(const Duration(hours: 24));
        if (times.where((t) => t.isAfter(dayAgo)).length >= 5) {
          throw const AppError(ErrorCodes.meetRateLimited);
        }
        times.add(_now);
        final pose = VerificationPose(
          verificationId: randomUuidV4(math.Random()),
          poseKey: 'thumb_up',
          expiresAt: _now.add(const Duration(minutes: 10)),
        );
        meet.poses[_uid] = pose;
        return pose;
      });

  @override
  Future<VerificationPoseStatus> submitVerification({
    required String verificationId,
    required String selfiePath,
    required String idempotencyKey,
  }) => idempotent('meet_submit_verification', idempotencyKey, () async {
    await gate();
    _require(feature: MeetFeature.photoVerification, needProfile: true);
    if (!meet.biometricConsent.contains(_uid)) {
      throw const AppError(ErrorCodes.consentRequired);
    }
    final pose = meet.poses[_uid];
    if (pose == null ||
        pose.verificationId != verificationId ||
        pose.status != VerificationPoseStatus.issued ||
        !(pose.expiresAt?.isAfter(_now) ?? false)) {
      throw const AppError(ErrorCodes.meetVerificationNotFound);
    }
    if (selfiePath != '$_uid/$verificationId.jpg' ||
        !db.uploadedObjects.containsKey(selfiePath)) {
      throw const AppError(ErrorCodes.uploadNotFound);
    }
    meet.poses[_uid] = pose.copyWith(status: VerificationPoseStatus.submitted);
    return VerificationPoseStatus.submitted;
  }, argsHash: '$verificationId|$selfiePath');

  @override
  Future<List<AppNotification>> accountNotices() async {
    await gate();
    return <AppNotification>[...?meet.accountNotices[_uid]?.reversed];
  }
}
