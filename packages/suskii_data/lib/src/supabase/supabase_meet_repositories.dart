import 'dart:async';
import 'dart:convert';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../meet_conversation_pages.dart';
import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// Suskii Meet v5 M1 over Supabase (design §6.6). Every read and write is a
/// `meet_*` function (contracts/v1 rpc-catalog): the Meet tables have no
/// client grant at all, so every visibility rule lives on the server. The
/// one exception is the caller's own rows of `notifications`.
///
/// Arguments are literal maps at each call site, so
/// `contracts/tools/check_frontend_calls.py` checks them against the
/// contract. Functions whose arguments have no default and take NULL for
/// "leave it alone" are called with `keepNulls`.
///
/// Media is never a URL: [SupabaseMeetMediaRepository] reads each object
/// through the authenticated endpoint, per request.

Map<String, dynamic> _object(Object? value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  throw const AppError(ErrorCodes.unknown);
}

List<Map<String, dynamic>> _list(Object? value) => <Map<String, dynamic>>[
  for (final row in (value as List<dynamic>? ?? const <dynamic>[]))
    if (row is Map) Map<String, dynamic>.from(row),
];

String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

class SupabaseMeetAccessRepository implements MeetAccessRepository {
  SupabaseMeetAccessRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<MeetState> getState() async =>
      MeetState.fromJson(_object(await _gw.rpc('meet_get_state')));

  @override
  Future<MeetCheckInResult> checkIn({
    required DateTime birthDate,
    required int guidelinesVersion,
    required String idempotencyKey,
  }) async => MeetCheckInResult.fromJson(
    _object(
      await _gw.rpc('meet_check_in', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_birth_date': _date(birthDate),
        'p_guidelines_version': guidelinesVersion,
      }),
    ),
  );

  @override
  Future<void> acceptGuidelines({
    required int version,
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_accept_guidelines', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_version': version,
    });
  }
}

class SupabaseMeetProfileRepository implements MeetProfileRepository {
  SupabaseMeetProfileRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<MeetMyProfile> getMyProfile() async =>
      MeetMyProfile.fromJson(_object(await _gw.rpc('meet_get_my_profile')));

  @override
  Future<MeetOwnProfile> saveProfile(
    MeetProfileDraft draft, {
    required String idempotencyKey,
  }) async => MeetOwnProfile.fromJson(
    _object(
      await _gw.rpc('meet_save_profile', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_first_name': draft.firstName,
        'p_bio': draft.bio,
        'p_intent': draft.intent?.wire,
        'p_gender': draft.genderWire,
        'p_show_gender': draft.showGender,
        'p_interests': draft.interests,
        'p_sensitive_consent': draft.sensitiveConsent,
      }, true),
    ),
  );

  @override
  Future<void> giveLocationConsent({required String idempotencyKey}) async {
    // `consents` is append-only: the latest row for a kind is the answer.
    // Reading it first keeps an area edit from adding a row every time.
    final uid = _gw.currentAuthUserId;
    if (uid != null) {
      try {
        final rows = await _gw.selectList(
          'consents',
          'granted',
          column: 'user_id',
          value: uid,
          inColumn: 'kind',
          inValues: const <Object>['location'],
          orderBy: 'id',
          ascending: false,
          limit: 1,
        );
        if (rows.isNotEmpty && rows.first['granted'] == true) return;
      } on AppError {
        // Unreadable: recording again is harmless.
      }
    }
    await _gw.rpc('record_consent', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_kind': 'location',
      'p_granted': true,
    });
  }

  @override
  Future<MeetAreaResult> setArea({
    required double lat,
    required double lng,
    required String idempotencyKey,
  }) async => MeetAreaResult.fromJson(
    _object(
      await _gw.rpc('meet_set_area', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_lat': lat,
        'p_lng': lng,
      }),
    ),
  );

  @override
  Future<void> setDiscoveryPrefs(
    MeetDiscoveryPrefs prefs, {
    required bool sensitiveConsent,
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_set_discovery_prefs', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_seeking': prefs.seeking.wire,
      'p_age_min': prefs.ageMin,
      'p_age_max': prefs.ageMax,
      'p_max_band_km': prefs.maxBandKm,
      'p_intents': <String>[for (final i in prefs.intents) i.wire],
      'p_sensitive_consent': sensitiveConsent,
    });
  }

  @override
  Future<MeetPhotoSubmission> submitPhoto({
    required String inboxPath,
    required String thumbInboxPath,
    required int position,
    required String idempotencyKey,
  }) async => MeetPhotoSubmission.fromJson(
    _object(
      await _gw.rpc('meet_submit_photo', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_inbox_path': inboxPath,
        'p_thumb_inbox_path': thumbInboxPath,
        'p_position': position,
      }),
    ),
  );

  @override
  Future<void> removePhoto(
    String photoId, {
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_remove_photo', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_photo_id': photoId,
    });
  }

  @override
  Future<void> reorderPhotos(
    List<String> photoIds, {
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_reorder_photos', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_photo_ids': photoIds,
    });
  }

  @override
  Future<String> savePrompt({
    required String promptKey,
    required String answer,
    required int position,
    required String idempotencyKey,
  }) async => (await _gw.rpc('meet_save_prompt', <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_prompt_key': promptKey,
    'p_answer': answer,
    'p_position': position,
  })) as String;

  @override
  Future<void> removePrompt(
    String promptId, {
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_remove_prompt', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_prompt_id': promptId,
    });
  }

  @override
  Future<void> setDiscoverable(
    bool discoverable, {
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_set_discoverable', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_discoverable': discoverable,
    });
  }

  @override
  Future<void> setPaused(bool paused, {required String idempotencyKey}) async {
    await _gw.rpc('meet_pause', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_paused': paused,
    });
  }

  @override
  Future<MeetPrivacy> setPrivacy(
    MeetPrivacy privacy, {
    required String idempotencyKey,
  }) async => MeetPrivacy.fromJson(
    _object(
      await _gw.rpc('meet_set_privacy', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_settings': <String, Object>{
          'hide_from_errand_contacts': privacy.hideFromErrandContacts,
          'show_gender': privacy.showGender,
          'read_receipts': privacy.readReceipts,
        },
      }),
    ),
  );

  @override
  Future<void> deleteMeetProfile({required String idempotencyKey}) async {
    await _gw.rpc('meet_delete_profile', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
    });
  }

  @override
  Future<DiscoveryCard> getProfile(String profileId) async {
    final row = await _gw.rpc('meet_get_profile', <String, Object?>{
      'p_profile_id': profileId,
    });
    if (row == null) throw const AppError(ErrorCodes.meetProfileNotFound);
    return DiscoveryCard.fromJson(_object(row));
  }
}

class SupabaseMeetDiscoveryRepository implements MeetDiscoveryRepository {
  SupabaseMeetDiscoveryRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<List<DiscoveryCard>> dailySet() async => <DiscoveryCard>[
    for (final row in _list(await _gw.rpc('meet_daily_set')))
      DiscoveryCard.fromJson(row),
  ];

  @override
  Future<NearbyPage> nearby({DistanceBand? band, int limit = 24}) async {
    final rows = _list(
      await _gw.rpc('meet_nearby', <String, Object?>{
        'p_band': band?.wire,
        'p_limit': limit,
      }),
    );
    // At the day's cap the only row is `{refreshes_at}`.
    if (rows.length == 1 && rows.first.containsKey('refreshes_at')) {
      return NearbyPage(
        cards: const <MeetCardLite>[],
        refreshesAt: DateTime.parse(rows.first['refreshes_at'] as String),
      );
    }
    return NearbyPage(
      cards: <MeetCardLite>[for (final row in rows) MeetCardLite.fromJson(row)],
    );
  }

  @override
  Future<SwipeResult> swipe({
    required String profileId,
    required SwipeAction action,
    LikeKind likeKind = LikeKind.like,
    required String idempotencyKey,
  }) async => SwipeResult.fromJson(
    _object(
      await _gw.rpc('meet_swipe', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_profile_id': profileId,
        'p_action': action.wire,
        'p_like_kind': likeKind.wire,
        'p_expected_cost': 0,
      }),
    ),
  );

  @override
  Future<SignalResult> sendSignal({
    required String profileId,
    required SignalKind kind,
    required String idempotencyKey,
  }) async => SignalResult.fromJson(
    _object(
      await _gw.rpc('meet_send_signal', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_profile_id': profileId,
        'p_kind': kind.wire,
        'p_expected_cost': 0,
      }),
    ),
  );

  @override
  Future<LikesSummary> likesSummary() async =>
      LikesSummary.fromJson(_object(await _gw.rpc('meet_likes_summary')));
}

class SupabaseMeetMatchRepository implements MeetMatchRepository {
  SupabaseMeetMatchRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<List<MeetMatch>> matches() async => <MeetMatch>[
    for (final row in _list(await _gw.rpc('meet_matches')))
      MeetMatch.fromJson(row),
  ];

  @override
  Future<void> unmatch(String matchId, {required String idempotencyKey}) async {
    await _gw.rpc('meet_unmatch', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_match_id': matchId,
    });
  }
}

class SupabaseMeetChatRepository implements MeetChatRepository {
  SupabaseMeetChatRepository(
    this._gw, {
    this.every = const Duration(seconds: 15),
  });

  final SupabaseGateway _gw;

  /// How often the streams re-read when no broadcast arrives.
  final Duration every;

  @override
  Future<List<MeetConversation>> conversations({
    DateTime? before,
    int limit = 30,
  }) async => <MeetConversation>[
    for (final row in _list(
      await _gw.rpc('meet_conversations', <String, Object?>{
        'p_before': before?.toUtc().toIso8601String(),
        'p_limit': limit,
      }),
    ))
      MeetConversation.fromJson(row),
  ];

  @override
  Stream<List<MeetConversation>> watchConversations({int limit = 30}) {
    final uid = _gw.currentAuthUserId;
    return _distinct(
      _gw.refreshes(
        topics: <String>[if (uid != null) 'user:$uid'],
        every: every,
      ),
      () => newestMeetConversations(this, limit),
      (list) => jsonEncode(<Object?>[for (final c in list) c.toJson()]),
    );
  }

  @override
  Future<MeetMessagePage> messages(
    String conversationId, {
    int? beforeId,
    int limit = kMeetMessagePage,
  }) async {
    final rows = _list(
      await _gw.rpc('meet_messages', <String, Object?>{
        'p_conversation_id': conversationId,
        'p_before_id': beforeId,
        'p_limit': limit,
      }),
    );
    final peer = rows.isEmpty ? null : rows.first['peer_last_read_id'];
    return MeetMessagePage(
      messages: <MeetMessage>[
        for (final row in rows) MeetMessage.fromJson(row),
      ],
      peerLastReadId: peer is num ? peer.toInt() : null,
    );
  }

  /// Unlike the errands chat's first version, an empty conversation emits
  /// an empty page and stays open (design §6.3: do not copy that bug).
  @override
  Stream<MeetMessagePage> watchMessages(String conversationId) => _distinct(
    _gw.refreshes(topics: <String>['meet:$conversationId'], every: every),
    () => messages(conversationId),
    (page) => jsonEncode(<Object?>[
      page.peerLastReadId,
      for (final m in page.messages) m.toJson(),
    ]),
  );

  @override
  Future<MeetSendResult> sendMessage({
    required String conversationId,
    required String body,
    MeetMessageKind kind = MeetMessageKind.text,
    required String idempotencyKey,
  }) async => MeetSendResult.fromJson(
    _object(
      await _gw.rpc('meet_send_message', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_conversation_id': conversationId,
        'p_body': body,
        'p_kind': kind == MeetMessageKind.emoji ? 'emoji' : 'text',
      }),
    ),
  );

  @override
  Future<void> markRead(String conversationId, int lastMessageId) async {
    await _gw.rpc('meet_mark_read', <String, Object?>{
      'p_conversation_id': conversationId,
      'p_last_message_id': lastMessageId,
    });
  }

  @override
  Future<void> reactToMessage({
    required String conversationId,
    required int messageId,
    String? emoji,
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_react_to_message', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_conversation_id': conversationId,
      'p_message_id': messageId,
      'p_emoji': emoji,
    }, true);
  }

  @override
  Future<void> sendTyping(String conversationId, {required String profileId}) =>
      _gw.broadcast('meet:$conversationId', 'meet.typing', <String, dynamic>{
        'profile_id': profileId,
      });

  @override
  Stream<MeetTyping> watchTyping(
    String conversationId, {
    required String peerProfileId,
  }) => _gw
      .broadcasts('meet:$conversationId', 'meet.typing')
      // A client send is unscreened: render nothing from it but the fact.
      .where((payload) => payload['profile_id'] == peerProfileId)
      .map(
        (_) => MeetTyping(profileId: peerProfileId, at: DateTime.now().toUtc()),
      );
}

class SupabaseMeetStatusRepository implements MeetStatusRepository {
  SupabaseMeetStatusRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<List<StatusRingEntry>> ring() async => <StatusRingEntry>[
    for (final row in _list(await _gw.rpc('meet_status_ring')))
      StatusRingEntry.fromJson(row),
  ];

  @override
  Future<MeetStatusPostResult> post(
    MeetStatusDraft draft, {
    required String idempotencyKey,
  }) async => MeetStatusPostResult.fromJson(
    _object(
      await _gw.rpc('meet_post_status', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_kind': draft.kind.wire,
        'p_body': draft.body,
        'p_background_key': draft.backgroundKey,
        'p_inbox_path': draft.inboxPath,
        'p_thumb_inbox_path': draft.thumbInboxPath,
        'p_audience': draft.audience.wire,
      }, true),
    ),
  );

  @override
  Future<void> delete(String statusId, {required String idempotencyKey}) async {
    await _gw.rpc('meet_delete_status', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_status_id': statusId,
    });
  }

  @override
  Future<void> view(String statusId) async {
    await _gw.rpc('meet_view_status', <String, Object?>{
      'p_status_id': statusId,
    });
  }

  @override
  Future<List<MeetStatusViewer>> viewers(String statusId) async =>
      <MeetStatusViewer>[
        for (final row in _list(
          await _gw.rpc('meet_status_viewers', <String, Object?>{
            'p_status_id': statusId,
          }),
        ))
          MeetStatusViewer(
            profile: MeetCardLite.fromJson(row),
            viewedAt: DateTime.parse(row['viewed_at'] as String),
          ),
      ];
}

class SupabaseMeetGameRepository implements MeetGameRepository {
  SupabaseMeetGameRepository(
    this._gw, {
    this.every = const Duration(seconds: 15),
  });

  final SupabaseGateway _gw;

  /// How often [watchRound] re-reads when no broadcast arrives.
  final Duration every;

  @override
  Future<List<MeetGame>> catalogue() async => <MeetGame>[
    for (final row in _list(await _gw.rpc('meet_game_catalogue')))
      MeetGame.fromJson(row),
  ];

  @override
  Future<GameRoundStart> start({
    required String conversationId,
    required String gameKey,
    required String idempotencyKey,
  }) async => GameRoundStart.fromJson(
    _object(
      await _gw.rpc('meet_start_game', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_conversation_id': conversationId,
        'p_game_key': gameKey,
        'p_expected_cost': 0,
      }),
    ),
  );

  @override
  Future<GameAnswerResult> answer({
    required String roundId,
    required GameAnswerInput answer,
    required String idempotencyKey,
  }) async => GameAnswerResult.fromJson(
    _object(
      await _gw.rpc('meet_answer_game', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_round_id': roundId,
        'p_answer': answer.toWire(),
      }),
    ),
  );

  @override
  Future<GameRound> round(String roundId) async => GameRound.fromJson(
    _object(
      await _gw.rpc('meet_get_round', <String, Object?>{'p_round_id': roundId}),
    ),
  );

  /// `meet_answer_game` broadcasts `meet.game` on the conversation's topic
  /// for every answer, so a broadcast there is the cue to read again. Once
  /// the round is revealed or expired nothing more can change, and the
  /// topic is left.
  @override
  Stream<GameRound> watchRound(String roundId) async* {
    final first = await round(roundId);
    yield first;
    if (first.state != GameRoundState.waiting) return;
    final seen = jsonEncode(first.toJson());
    // `yield*`, not `await for`: a cancelled `async*` stream stops only at its
    // next `yield`, so a screen closed while the round waits would leave the
    // re-reads and the topic running until the round changed, and for good
    // after a block. `yield*` passes the cancel straight through.
    yield* _distinct(
          _gw.refreshes(
            topics: <String>['meet:${first.conversationId}'],
            every: every,
          ),
          () => round(roundId),
          (r) => jsonEncode(r.toJson()),
        )
        // `_distinct` reports a failure until its own first value, but the
        // screen already has the round: a failed re-read keeps it as it is,
        // and the next broadcast or tick tries again.
        .handleError((Object _) {})
        .skipWhile((r) => jsonEncode(r.toJson()) == seen)
        .transform(_throughReveal);
  }

  @override
  Future<DailyQuestion?> dailyQuestion() async {
    final row = await _gw.rpc('meet_daily_question');
    return row == null ? null : DailyQuestion.fromJson(_object(row));
  }

  @override
  Future<void> answerDailyQuestion({
    required int choice,
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_answer_daily_question', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_answer': <String, Object>{'choice': choice},
    });
  }
}

class SupabaseMeetSafetyRepository implements MeetSafetyRepository {
  SupabaseMeetSafetyRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<MeetReportReceipt> report({
    required MeetSubjectKind subjectKind,
    String? subjectId,
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  }) async {
    final row = _object(
      await _gw.rpc('meet_report', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_subject_kind': subjectKind.wire,
        'p_subject_id': subjectKind == MeetSubjectKind.none ? null : subjectId,
        'p_reason_code': reason.wire,
        'p_details': details,
        'p_block': block,
      }, true),
    );
    // `meet_report` answers with the id alone: what was asked is what is done,
    // except that a concern about nobody blocks nobody.
    return MeetReportReceipt(
      reportId: row['report_id'] as String,
      blocked: block && subjectKind != MeetSubjectKind.none,
    );
  }

  @override
  Future<List<MeetEndedChat>> endedChats() async => <MeetEndedChat>[
    for (final row in _list(await _gw.rpc('meet_ended_chats')))
      MeetEndedChat.fromJson(row),
  ];

  @override
  Future<void> block(String profileId, {required String idempotencyKey}) async {
    await _gw.rpc('meet_block', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_profile_id': profileId,
    });
  }

  @override
  Future<void> unblock(
    String profileId, {
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_unblock', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_profile_id': profileId,
    });
  }

  @override
  Future<List<BlockedProfile>> blockedProfiles() async => <BlockedProfile>[
    for (final row in _list(await _gw.rpc('meet_blocked_profiles')))
      BlockedProfile.fromJson(row),
  ];

  @override
  Future<VerificationPose> verificationPose({
    required String idempotencyKey,
  }) async => VerificationPose.fromJson(
    _object(
      await _gw.rpc('meet_verification_pose', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
      }),
    ),
  );

  @override
  Future<VerificationPoseStatus> submitVerification({
    required String verificationId,
    required String selfiePath,
    required String idempotencyKey,
  }) async {
    await _gw.rpc('meet_submit_verification', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_verification_id': verificationId,
      'p_selfie_path': selfiePath,
    });
    return VerificationPoseStatus.submitted;
  }

  @override
  Future<List<AppNotification>> accountNotices() async => <AppNotification>[
    for (final row in await _gw.selectList(
      'notifications',
      'id, kind, title_key, body_key, deep_link, read_at, created_at',
      column: 'kind',
      value: 'meet_account',
      orderBy: 'id',
      ascending: false,
      limit: 50,
    ))
      appNotificationFromRow(row),
  ];
}

/// Meet photos, read per request through the authenticated object endpoint
/// under `meet_media_visible_to`, so a block takes effect on the next fetch
/// (design §2.7, §8.5). `SNetworkPhoto` takes [read] as its loader.
class SupabaseMeetMediaRepository {
  SupabaseMeetMediaRepository(this._gw);

  final SupabaseGateway _gw;

  static const String bucket = 'meet-media';

  Future<List<int>> read(String path) => _gw.authenticatedObject(bucket, path);
}

/// Rounds up to and including the first that is no longer waiting, then done:
/// ending cancels the source, which leaves the conversation's topic.
final StreamTransformer<GameRound, GameRound> _throughReveal =
    StreamTransformer<GameRound, GameRound>.fromHandlers(
      handleData: (round, sink) {
        sink.add(round);
        if (round.state != GameRoundState.waiting) sink.close();
      },
    );

/// Runs [read] on each tick, one at a time, and emits only what differs from
/// the last emission. A failure is an error only before the first value.
Stream<T> _distinct<T>(
  Stream<void> ticks,
  Future<T> Function() read,
  String Function(T) fingerprint,
) {
  StreamSubscription<void>? sub;
  var reading = false;
  var again = false;
  var emitted = false;
  String? last;
  late final StreamController<T> controller;
  Future<void> run() async {
    if (reading) {
      again = true;
      return;
    }
    reading = true;
    try {
      do {
        again = false;
        try {
          final value = await read();
          if (controller.isClosed) return;
          final print = fingerprint(value);
          if (print != last) {
            last = print;
            controller.add(value);
          }
          emitted = true;
        } on Object catch (error) {
          if (!emitted && !controller.isClosed) controller.addError(error);
        }
      } while (again && !controller.isClosed);
    } finally {
      reading = false;
    }
  }

  controller = StreamController<T>(
    onListen: () => sub = ticks.listen((_) => unawaited(run())),
    onCancel: () async => sub?.cancel(),
  );
  return controller.stream;
}

/// Suskii Meet VIP, the server's side (the store purchase itself goes
/// through `SubscriptionStore`). The server decides the perks from the
/// RevenueCat webhook and its own REST check; `sync` only asks it to look
/// now instead of waiting for the webhook.
class SupabaseMeetSubscriptionRepository implements MeetSubscriptionRepository {
  SupabaseMeetSubscriptionRepository(this._gw);

  final SupabaseGateway _gw;

  @override
  Future<MeetSubscription> getMySubscription() async {
    final answer = await _gw.rpc('my_meet_subscription');
    // A set-returning function arrives as a list of one row.
    final row = answer is List
        ? _list(answer).firstOrNull
        : (answer is Map ? Map<String, dynamic>.from(answer) : null);
    return row == null ? MeetSubscription.none : MeetSubscription.fromJson(row);
  }

  @override
  Future<MeetSubscription> syncFromStore() async => MeetSubscription.fromJson(
    await _gw.invokeFunction('meet-subscription', <String, Object?>{
      'action': 'sync',
    }),
  );

  @override
  Future<MeetBoostSyncOutcome> syncBoostPurchase({
    required String transactionId,
  }) async {
    final answer = await _gw.invokeFunction(
      'meet-subscription',
      <String, Object?>{
        'action': 'boost_sync',
        'transaction_id': transactionId,
      },
    );
    return MeetBoostSyncOutcome.fromWire(answer['outcome']);
  }

  @override
  Future<String> customerRef() async {
    final ref = await _gw.rpc('meet_billing_customer_ref');
    if (ref is String && ref.isNotEmpty) return ref;
    throw const AppError(ErrorCodes.unknown);
  }

  @override
  Future<MeetEntitlements> getMyEntitlements() async =>
      MeetEntitlements.fromJson(_object(await _gw.rpc('my_meet_entitlements')));
}

/// Explore and the tier perks (ADR-0036, ADR-0038). Perk refusals arrive as
/// ERR_MEET_PERK_REQUIRED with the perk in the error details.
class SupabaseMeetExploreRepository implements MeetExploreRepository {
  SupabaseMeetExploreRepository(this._gw);

  final SupabaseGateway _gw;

  List<ExploreCard> _cards(Object? rows) => <ExploreCard>[
    for (final row in _list(rows)) ExploreCard.fromJson(row),
  ];

  @override
  Future<ExplorePage> explore({
    ExploreTab tab = ExploreTab.nearby,
    int offset = 0,
    int limit = 24,
  }) async => ExplorePage.fromJson(
    _object(
      await _gw.rpc('meet_explore', <String, Object?>{
        'p_tab': tab.wire,
        'p_offset': offset,
        'p_limit': limit,
      }),
    ),
  );

  @override
  Future<List<ExploreCard>> featured({int limit = 20}) async => _cards(
    await _gw.rpc('meet_featured', <String, Object?>{'p_limit': limit}),
  );

  @override
  Future<MeetActivityCounts> activityCounts() async =>
      MeetActivityCounts.fromJson(
        _object(await _gw.rpc('meet_activity_counts')),
      );

  @override
  Future<List<ExploreCard>> likesReceived({int limit = 30}) async => _cards(
    await _gw.rpc('meet_likes_received', <String, Object?>{'p_limit': limit}),
  );

  @override
  Future<List<ExploreCard>> profileVisitors({int limit = 30}) async => _cards(
    await _gw.rpc('meet_profile_visitors', <String, Object?>{'p_limit': limit}),
  );

  @override
  Future<MeetMemberDetails> memberDetails(String profileId) async {
    final row = await _gw.rpc('meet_get_profile', <String, Object?>{
      'p_profile_id': profileId,
    });
    if (row == null) throw const AppError(ErrorCodes.meetProfileNotFound);
    return MeetMemberDetails.fromJson(_object(row));
  }

  @override
  Future<MeetBasics> setBasics(
    MeetBasics basics, {
    MeetBasics? before,
    List<String>? languages,
    bool sensitiveConsent = false,
  }) async {
    final answer = await _gw.rpc('meet_set_basics', <String, Object?>{
      'p_basics': <String, Object?>{
        ...basics.toJsonChangedFrom(before),
        'languages': ?languages,
      },
      'p_sensitive_consent': sensitiveConsent,
    });
    return MeetBasics.fromJson(
      answer is Map ? Map<String, dynamic>.from(answer) : null,
    );
  }

  @override
  Future<MeetMoodResult> setMood(String? mood) async => MeetMoodResult.fromJson(
    _object(
      await _gw.rpc('meet_set_mood', <String, Object?>{'p_mood': mood}, true),
    ),
  );

  @override
  Future<MeetBoostStatus> boostStatus() async =>
      MeetBoostStatus.fromJson(_object(await _gw.rpc('meet_boost_status')));

  @override
  Future<MeetBoostResult> boost({required String idempotencyKey}) async =>
      MeetBoostResult.fromJson(
        _object(
          await _gw.rpc('meet_boost', <String, Object?>{
            'p_idempotency_key': idempotencyKey,
          }),
        ),
      );

  @override
  Future<MeetRewindResult> rewind({required String idempotencyKey}) async =>
      MeetRewindResult.fromJson(
        _object(
          await _gw.rpc('meet_rewind', <String, Object?>{
            'p_idempotency_key': idempotencyKey,
          }),
        ),
      );

  @override
  Future<MeetMemberPrefs> memberPrefs() async =>
      MeetMemberPrefs.fromJson(_object(await _gw.rpc('meet_member_prefs')));

  @override
  Future<MeetMemberPrefs> setMemberPrefs(MeetMemberPrefsPatch patch) async =>
      MeetMemberPrefs.fromJson(
        _object(
          await _gw.rpc('meet_set_member_prefs', <String, Object?>{
            'p_prefs': patch.toJson(),
          }),
        ),
      );

  @override
  Future<MeetReachSendResult> sendReachRequest({
    required String profileId,
    required String message,
    required String idempotencyKey,
  }) async => MeetReachSendResult.fromJson(
    _object(
      await _gw.rpc('meet_send_reach_request', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_profile_id': profileId,
        'p_message': message,
      }),
    ),
  );

  @override
  Future<List<MeetReachRequest>> reachRequests({bool inbox = true}) async =>
      <MeetReachRequest>[
        for (final row in _list(
          await _gw.rpc('meet_reach_requests', <String, Object?>{
            'p_box': inbox ? 'inbox' : 'sent',
          }),
        ))
          MeetReachRequest.fromJson(row),
      ];

  @override
  Future<String?> respondReachRequest({
    required String requestId,
    required bool accept,
    required String idempotencyKey,
  }) async {
    final answer = _object(
      await _gw.rpc('meet_respond_reach_request', <String, Object?>{
        'p_idempotency_key': idempotencyKey,
        'p_request_id': requestId,
        'p_accept': accept,
      }),
    );
    return answer['conversation_id'] as String?;
  }

  @override
  Future<List<MeetAreaCount>> areaMap() async => <MeetAreaCount>[
    for (final row in _list(await _gw.rpc('meet_area_map')))
      MeetAreaCount.fromJson(row),
  ];
}
