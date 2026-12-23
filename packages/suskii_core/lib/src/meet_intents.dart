/// The `IdempotencyKeys` intent names for Suskii Meet (design §6.7), in one
/// place so every screen names the same intent the same way.
///
/// An intent must be exactly one user intention: specific enough that two
/// genuine actions never share a key (a like of Ada and a like of Tobi), and
/// stable enough that a retry of one action reuses it. Call
/// `IdempotencyKeys.done(intent)` after success, never after a failure.
abstract final class MeetIntents {
  /// Names the date. The server hashes whether it makes an adult with the
  /// key, so one key for two dates would refuse the corrected one
  /// (ERR_IDEMPOTENCY_KEY_REUSED) after an answer that was lost.
  static String checkIn(DateTime birthDate) =>
      'meet.checkin:${birthDate.year}-${birthDate.month}-${birthDate.day}';
  static const String acceptGuidelines = 'meet.guidelines.accept';
  static const String saveProfile = 'meet.profile.save';
  static const String setArea = 'meet.area';
  static const String locationConsent = 'meet.area.consent';
  static const String setPrefs = 'meet.prefs';
  static const String deleteProfile = 'meet.profile.delete';
  static const String reorderPhotos = 'meet.photo.reorder';
  static const String verificationPose = 'meet.verify.pose';

  // A setting's intent names the value it sets. The server hashes the
  // arguments with the key, so one key for both values of a toggle would
  // refuse the way back (ERR_IDEMPOTENCY_KEY_REUSED) whenever the first
  // change committed and its answer was lost.
  static String setDiscoverable(bool visible) => 'meet.discoverable:$visible';
  static String setPaused(bool paused) => 'meet.pause:$paused';
  static String setPrivacy({
    required bool hideFromErrandContacts,
    required bool showGender,
    required bool readReceipts,
  }) => 'meet.privacy:$hideFromErrandContacts:$showGender:$readReceipts';

  static String submitPhoto(int position) => 'meet.photo.submit:$position';
  static String removePhoto(String photoId) => 'meet.photo.remove:$photoId';
  static String savePrompt(int position) => 'meet.prompt.save:$position';
  static String removePrompt(String promptId) => 'meet.prompt.remove:$promptId';
  static String swipe(String profileId) => 'meet.swipe:$profileId';

  /// One wink (or poke) to one person per local day.
  static String signal(String kind, String profileId, String localDate) =>
      'meet.signal:$kind:$profileId:$localDate';
  static String unmatch(String matchId) => 'meet.unmatch:$matchId';

  /// [draftId] is a State field minted per draft and reset on success, so
  /// two identical messages in a row are two intents.
  static String send(String conversationId, String draftId) =>
      'meet.send:$conversationId:$draftId';
  static String react(String conversationId, int messageId) =>
      'meet.react:$conversationId:$messageId';

  /// Names everything the server hashes with the key: a reason, a sentence or
  /// the block changed after an answer that was lost is a new report.
  static String report(
    String subjectKind,
    String? subjectId, {
    required String reason,
    required String? details,
    required bool block,
  }) =>
      'meet.report:$subjectKind:${subjectId ?? '-'}:$reason:$block:'
      '${details ?? ''}';
  static String block(String profileId) => 'meet.block:$profileId';
  static String unblock(String profileId) => 'meet.unblock:$profileId';
  static String postStatus(String draftId) => 'meet.status.post:$draftId';
  static String deleteStatus(String statusId) => 'meet.status.delete:$statusId';

  /// [nonce] distinguishes a second round of the same game in the same chat.
  static String startGame(
    String conversationId,
    String gameKey,
    String nonce,
  ) => 'meet.game.start:$conversationId:$gameKey:$nonce';
  static String answerGame(String roundId) => 'meet.game.answer:$roundId';
  static String answerDailyQuestion(String localDate) =>
      'meet.daily_question:$localDate';
  static String submitVerification(String verificationId) =>
      'meet.verify.submit:$verificationId';

  /// The free weekly boost and the Gold rewind: one intent each, held until
  /// it succeeds.
  static const String boost = 'meet.boost';
  static const String rewind = 'meet.rewind';

  /// One pending request per pair is all the server allows.
  static String reachRequest(String profileId) => 'meet.reach:$profileId';
  static String respondReach(String requestId, bool accept) =>
      'meet.reach.respond:$requestId:$accept';
}
