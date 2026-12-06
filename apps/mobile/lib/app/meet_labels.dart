import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Localised labels for the Meet wire values (Suskii Meet v5, M1-PR10), so
/// every Meet screen names a band, an intent or a reason the same way.
/// Server keys the app does not know fall back to a neutral string, never
/// to the raw key.
abstract final class MeetLabels {
  static String band(AppLocalizations l10n, DistanceBand band) =>
      switch (band) {
        DistanceBand.under5 => l10n.meetBandUnder5,
        DistanceBand.fiveToTen => l10n.meetBand5to10,
        DistanceBand.tenToTwentyFive => l10n.meetBand10to25,
        DistanceBand.twentyFiveToFifty => l10n.meetBand25to50,
        DistanceBand.over50 => l10n.meetBandOver50,
      };

  /// Never "online": activity is a day or a week (D20).
  static String? activity(AppLocalizations l10n, ActivityBand? active) =>
      switch (active) {
        ActivityBand.today => l10n.meetActiveToday,
        ActivityBand.thisWeek => l10n.meetActiveThisWeek,
        null => null,
      };

  static String intent(AppLocalizations l10n, MeetIntent intent) =>
      switch (intent) {
        MeetIntent.love => l10n.meetIntentLove,
        MeetIntent.friendship => l10n.meetIntentFriendship,
        MeetIntent.hangout => l10n.meetIntentHangout,
        MeetIntent.open => l10n.meetIntentOpen,
      };

  static String tag(AppLocalizations l10n, String tag) => switch (tag) {
    'new_here' => l10n.meetTagNewHere,
    'popular' => l10n.meetTagPopular,
    _ => l10n.meetVerified,
  };

  static String reportReason(AppLocalizations l10n, MeetReportReason reason) =>
      switch (reason) {
        MeetReportReason.underage => l10n.meetReportUnderage,
        MeetReportReason.childSafety => l10n.meetReportChildSafety,
        MeetReportReason.askingForGifts => l10n.meetReportAskingForGifts,
        MeetReportReason.scamOrMoneyRequest => l10n.meetReportScam,
        MeetReportReason.sexualContent => l10n.meetReportSexual,
        MeetReportReason.harassment => l10n.meetReportHarassment,
        MeetReportReason.fakeOrImpersonation => l10n.meetReportFake,
        MeetReportReason.contactSharing => l10n.meetReportContactSharing,
        MeetReportReason.hate => l10n.meetReportHate,
        MeetReportReason.threatOrViolence => l10n.meetReportThreats,
        MeetReportReason.spam => l10n.meetReportSpam,
        MeetReportReason.offlineSafety => l10n.meetReportOfflineSafety,
        MeetReportReason.other => l10n.meetReportOther,
      };

  /// The banner for a message the contact filter refused. The category only,
  /// never the words that matched (that would teach evasion).
  static String blockedReason(AppLocalizations l10n, String? reason) =>
      switch (reason) {
        'contact' => l10n.meetBlockedReasonContact,
        'solicitation' || 'scam' => l10n.meetBlockedReasonSolicitation,
        _ => l10n.meetBlockedReasonOther,
      };

  static String gameTitle(AppLocalizations l10n, String gameKey) =>
      switch (gameKey) {
        'this_or_that' => l10n.meetGameThisOrThat,
        'compatibility_quiz' => l10n.meetGameCompatibility,
        'light_truth_or_dare' => l10n.meetGameTruthOrDare,
        _ => l10n.meetGameDailyQuestion,
      };

  static String pose(AppLocalizations l10n, String poseKey) =>
      switch (poseKey) {
        'two_fingers_left' => l10n.meetPoseTwoFingersLeft,
        'thumb_up' => l10n.meetPoseThumbUp,
        'hand_on_chin' => l10n.meetPoseHandOnChin,
        'touch_ear' => l10n.meetPoseTouchEar,
        'wave_right' => l10n.meetPoseWaveRight,
        _ => l10n.meetPosePointUp,
      };

  /// An interest key from the catalogue; a key added on the server before
  /// the app knows it is shown capitalised rather than hidden.
  static String interest(AppLocalizations l10n, String key) =>
      _interests(l10n)[key] ??
      (key.isEmpty ? key : key[0].toUpperCase() + key.substring(1));

  static String prompt(AppLocalizations l10n, String key) =>
      _prompts(l10n)[key] ?? key.replaceAll('_', ' ');

  /// `notification.meet.*` keys as the server writes them (title or body).
  /// Lock screens carry nothing personal: none of these names anybody.
  static String? notification(
    AppLocalizations l10n,
    String key,
  ) => switch (key) {
    'notification.meet.reach.title' => l10n.notifMeetReachTitle,
    'notification.meet.reach.body' => l10n.notifMeetReachBody,
    'notification.meet.reach_accepted.title' =>
      l10n.notifMeetReachAcceptedTitle,
    'notification.meet.reach_accepted.body' => l10n.notifMeetReachAcceptedBody,
    'notification.meet.like.title' => l10n.notifMeetLikeTitle,
    'notification.meet.like.body' => l10n.notifMeetLikeBody,
    'notification.meet.super_interest.title' =>
      l10n.notifMeetSuperInterestTitle,
    'notification.meet.super_interest.body' => l10n.notifMeetSuperInterestBody,
    'notification.meet.wink.title' => l10n.notifMeetWinkTitle,
    'notification.meet.wink.body' => l10n.notifMeetWinkBody,
    'notification.meet.poke.title' => l10n.notifMeetPokeTitle,
    'notification.meet.poke.body' => l10n.notifMeetPokeBody,
    'notification.meet.match.title' => l10n.notifMeetMatchTitle,
    'notification.meet.match.body' => l10n.notifMeetMatchBody,
    'notification.meet.match_reminder.title' =>
      l10n.notifMeetMatchReminderTitle,
    'notification.meet.match_reminder.body' => l10n.notifMeetMatchReminderBody,
    'notification.meet.message.title' => l10n.notifMeetMessageTitle,
    'notification.meet.message.body' => l10n.notifMeetMessageBody,
    'notification.meet.verification.title' => l10n.notifMeetVerificationTitle,
    'notification.meet.verification.approved' =>
      l10n.notifMeetVerificationApproved,
    'notification.meet.verification.rejected' =>
      l10n.notifMeetVerificationRejected,
    'notification.meet.review.title' => l10n.notifMeetReviewTitle,
    'notification.meet.review.upheld' => l10n.notifMeetReviewUpheld,
    'notification.meet.review.overturned' => l10n.notifMeetReviewOverturned,
    'notification.meet.warning.title' => l10n.notifMeetWarningTitle,
    'notification.meet.warning.body' => l10n.notifMeetWarningBody,
    'notification.meet.suspended.title' => l10n.notifMeetSuspendedTitle,
    'notification.meet.suspended.body' => l10n.notifMeetSuspendedBody,
    'notification.meet.lifted.title' => l10n.notifMeetLiftedTitle,
    'notification.meet.lifted.body' => l10n.notifMeetLiftedBody,
    _ => null,
  };

  static Map<String, String> _interests(AppLocalizations l10n) =>
      <String, String>{
        'afrobeats': l10n.meetInterestAfrobeats,
        'music': l10n.meetInterestMusic,
        'dancing': l10n.meetInterestDancing,
        'karaoke': l10n.meetInterestKaraoke,
        'cooking': l10n.meetInterestCooking,
        'foodie': l10n.meetInterestFoodie,
        'coffee': l10n.meetInterestCoffee,
        'travel': l10n.meetInterestTravel,
        'beach': l10n.meetInterestBeach,
        'hiking': l10n.meetInterestHiking,
        'nature': l10n.meetInterestNature,
        'fitness': l10n.meetInterestFitness,
        'football': l10n.meetInterestFootball,
        'basketball': l10n.meetInterestBasketball,
        'reading': l10n.meetInterestReading,
        'writing': l10n.meetInterestWriting,
        'poetry': l10n.meetInterestPoetry,
        'movies': l10n.meetInterestMovies,
        'nollywood': l10n.meetInterestNollywood,
        'series': l10n.meetInterestSeries,
        'comedy': l10n.meetInterestComedy,
        'gaming': l10n.meetInterestGaming,
        'art': l10n.meetInterestArt,
        'photography': l10n.meetInterestPhotography,
        'fashion': l10n.meetInterestFashion,
        'tech': l10n.meetInterestTech,
        'business': l10n.meetInterestBusiness,
        'faith': l10n.meetInterestFaith,
        'volunteering': l10n.meetInterestVolunteering,
        'pets': l10n.meetInterestPets,
      };

  static Map<String, String> _prompts(AppLocalizations l10n) =>
      <String, String>{
        'sunday': l10n.meetPromptSunday,
        'green_flag': l10n.meetPromptGreenFlag,
        'red_flag': l10n.meetPromptRedFlag,
        'perfect_weekend': l10n.meetPromptPerfectWeekend,
        'best_meal': l10n.meetPromptBestMeal,
        'comfort_food': l10n.meetPromptComfortFood,
        'travel_dream': l10n.meetPromptTravelDream,
        'hidden_talent': l10n.meetPromptHiddenTalent,
        'favourite_song': l10n.meetPromptFavouriteSong,
        'first_date_idea': l10n.meetPromptFirstDateIdea,
        'makes_me_laugh': l10n.meetPromptMakesMeLaugh,
        'proud_of': l10n.meetPromptProudOf,
        'never_without': l10n.meetPromptNeverWithout,
        'simple_pleasure': l10n.meetPromptSimplePleasure,
        'learning_now': l10n.meetPromptLearningNow,
        'dream_job': l10n.meetPromptDreamJob,
        'unpopular_opinion': l10n.meetPromptUnpopularOpinion,
        'together_we_could': l10n.meetPromptTogetherWeCould,
        'small_win': l10n.meetPromptSmallWin,
        'best_advice': l10n.meetPromptBestAdvice,
      };
}
