import '../entities/meet/discovery.dart';
import '../entities/meet/icebreaker.dart';
import '../entities/meet/meet_chat.dart';
import '../entities/meet/meet_match.dart';
import '../entities/meet/meet_profile.dart';
import '../entities/meet/meet_safety.dart';
import '../entities/meet/meet_state.dart';
import '../entities/meet/meet_status.dart';

/// ---------------------------------------------------------------------------
/// Suskii Meet v5, milestone M1 (design §4.2, §6.5). One interface per area;
/// method names are shared by the app and the website, for parity.
///
/// Every mutating method takes `idempotencyKey`: one key per intent, held in
/// `IdempotencyKeys` under the intents `MeetIntents` names, reused only when
/// retrying that intent. Strangers are addressed by Meet profile id, never by
/// auth uid (D15). Refusals that record something (an under-18 check-in, a
/// blocked message) come back as a status, never as an error (D24).
///
/// Errors arrive as `AppError` with the `ERR_MEET_*` codes in
/// `contracts/v1/error-codes/codes.json`.
/// ---------------------------------------------------------------------------

/// The gate: whether Meet is on, eligibility, guidelines.
abstract interface class MeetAccessRepository {
  /// Works with Meet off (answers `v5: false`, the legacy meet-ups page).
  Future<MeetState> getState();

  /// The birth date is taken once and never stored for somebody under 18.
  /// A refusal is [MeetCheckInStatus.refused], not an error.
  Future<MeetCheckInResult> checkIn({
    required DateTime birthDate,
    required int guidelinesVersion,
    required String idempotencyKey,
  });

  Future<void> acceptGuidelines({
    required int version,
    required String idempotencyKey,
  });
}

/// The caller's own Meet profile, photos and settings, and other profiles.
abstract interface class MeetProfileRepository {
  Future<MeetMyProfile> getMyProfile();

  /// Null fields of [draft] are left alone. Profile text is screened: a
  /// phone number, email, link or handle raises
  /// ERR_MEET_CONTACT_NOT_ALLOWED and money talk
  /// ERR_MEET_SOLICITATION_NOT_ALLOWED, with nothing saved.
  Future<MeetOwnProfile> saveProfile(
    MeetProfileDraft draft, {
    required String idempotencyKey,
  });

  /// Records the `location` consent the approximate-area disclosure asks
  /// for, unless the latest one on record is already a grant. [setArea]
  /// raises ERR_CONSENT_REQUIRED without it.
  Future<void> giveLocationConsent({required String idempotencyKey});

  /// Only the ~5 km cell is kept; the coordinates are discarded on the
  /// server. Once every 6 hours (ERR_MEET_RATE_LIMITED). Needs the
  /// `location` consent ([giveLocationConsent]) first.
  Future<MeetAreaResult> setArea({
    required double lat,
    required double lng,
    required String idempotencyKey,
  });

  Future<void> setDiscoveryPrefs(
    MeetDiscoveryPrefs prefs, {
    required bool sensitiveConsent,
    required String idempotencyKey,
  });

  /// Files two objects already uploaded to `meet-inbox/<uid>/` (the 1080 px
  /// photo and the 320 px thumb). Reuse the uploaded paths on a retry.
  Future<MeetPhotoSubmission> submitPhoto({
    required String inboxPath,
    required String thumbInboxPath,
    required int position,
    required String idempotencyKey,
  });

  Future<void> removePhoto(String photoId, {required String idempotencyKey});

  Future<void> reorderPhotos(
    List<String> photoIds, {
    required String idempotencyKey,
  });

  /// Returns the prompt's id.
  Future<String> savePrompt({
    required String promptKey,
    required String answer,
    required int position,
    required String idempotencyKey,
  });

  Future<void> removePrompt(String promptId, {required String idempotencyKey});

  /// Turning it on needs a clean first name, an approved photo and an area
  /// (ERR_MEET_PROFILE_INCOMPLETE). Turning it off always works.
  Future<void> setDiscoverable(
    bool discoverable, {
    required String idempotencyKey,
  });

  Future<void> setPaused(bool paused, {required String idempotencyKey});

  Future<MeetPrivacy> setPrivacy(
    MeetPrivacy privacy, {
    required String idempotencyKey,
  });

  /// Erases the Meet profile and everything in it; the birth date stays set.
  Future<void> deleteMeetProfile({required String idempotencyKey});

  /// A full card. ERR_MEET_PROFILE_NOT_FOUND covers blocked, paused, held,
  /// suspended, far and missing alike; never explain which.
  Future<DiscoveryCard> getProfile(String profileId);
}

/// Today's faces, Nearby, likes and signals.
abstract interface class MeetDiscoveryRepository {
  /// Today's finite set. Empty once acted on: "new ones tomorrow".
  Future<List<DiscoveryCard>> dailySet();

  /// People by distance band, ordered by activity. Each call returns people
  /// not shown yet today.
  Future<NearbyPage> nearby({DistanceBand? band, int limit = 24});

  Future<SwipeResult> swipe({
    required String profileId,
    required SwipeAction action,
    LikeKind likeKind = LikeKind.like,
    required String idempotencyKey,
  });

  Future<SignalResult> sendSignal({
    required String profileId,
    required SignalKind kind,
    required String idempotencyKey,
  });

  /// Reading it clears the Likes badge.
  Future<LikesSummary> likesSummary();
}

abstract interface class MeetMatchRepository {
  /// Pending (counting down) first, then active. Expired ones are gone.
  Future<List<MeetMatch>> matches();

  /// Permanent: closes the conversation, and the pair never meets again.
  Future<void> unmatch(String matchId, {required String idempotencyKey});
}

abstract interface class MeetChatRepository {
  Future<List<MeetConversation>> conversations({
    DateTime? before,
    int limit = 30,
  });

  /// The list, re-read on `user` inbox changes and a timer.
  Stream<List<MeetConversation>> watchConversations();

  /// Newest first. [beforeId] pages back.
  Future<MeetMessagePage> messages(
    String conversationId, {
    int? beforeId,
    int limit = 50,
  });

  /// Re-read on every `meet:{conversation_id}` event and a timer. Stays open
  /// when the conversation is empty.
  Stream<MeetMessagePage> watchMessages(String conversationId);

  /// A block by the contact filter is [MeetSendStatus.blocked], not an error.
  Future<MeetSendResult> sendMessage({
    required String conversationId,
    required String body,
    MeetMessageKind kind = MeetMessageKind.text,
    required String idempotencyKey,
  });

  /// Forward only; takes no key.
  Future<void> markRead(String conversationId, int lastMessageId);

  /// A null [emoji] removes the caller's reaction.
  Future<void> reactToMessage({
    required String conversationId,
    required int messageId,
    String? emoji,
    required String idempotencyKey,
  });

  /// `meet.typing` with the caller's own Meet profile id. At most every 3 s.
  Future<void> sendTyping(String conversationId, {required String profileId});

  /// The other member's typing. Ignores events naming anybody else.
  Stream<MeetTyping> watchTyping(
    String conversationId, {
    required String peerProfileId,
  });
}

abstract interface class MeetStatusRepository {
  Future<List<StatusRingEntry>> ring();

  Future<MeetStatusPostResult> post(
    MeetStatusDraft draft, {
    required String idempotencyKey,
  });

  Future<void> delete(String statusId, {required String idempotencyKey});

  /// Idempotent on the server; takes no key.
  Future<void> view(String statusId);

  /// The poster only.
  Future<List<MeetStatusViewer>> viewers(String statusId);
}

abstract interface class MeetGameRepository {
  Future<List<MeetGame>> catalogue();

  Future<GameRoundStart> start({
    required String conversationId,
    required String gameKey,
    required String idempotencyKey,
  });

  Future<GameAnswerResult> answer({
    required String roundId,
    required GameAnswerInput answer,
    required String idempotencyKey,
  });

  Future<GameRound> round(String roundId);

  /// Null when there is no question today.
  Future<DailyQuestion?> dailyQuestion();

  Future<void> answerDailyQuestion({
    required int choice,
    required String idempotencyKey,
  });
}

/// Reports, blocks and photo verification. Work while suspended.
abstract interface class MeetSafetyRepository {
  /// [subjectId] is null only for [MeetSubjectKind.none] (a child-safety
  /// concern with no subject). Blocks too unless [block] is false.
  Future<MeetReportReceipt> report({
    required MeetSubjectKind subjectKind,
    String? subjectId,
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  });

  Future<void> block(String profileId, {required String idempotencyKey});

  /// A match is never restored by an unblock.
  Future<void> unblock(String profileId, {required String idempotencyKey});

  Future<List<BlockedProfile>> blockedProfiles();

  /// Needs the `biometric` consent recorded first (ERR_CONSENT_REQUIRED).
  Future<VerificationPose> verificationPose({required String idempotencyKey});

  Future<VerificationPoseStatus> submitVerification({
    required String verificationId,
    required String selfiePath,
    required String idempotencyKey,
  });
}
