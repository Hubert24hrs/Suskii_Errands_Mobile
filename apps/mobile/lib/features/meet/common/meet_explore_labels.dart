import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Localised labels for the Explore and perk wire values (ADR-0036,
/// ADR-0038). A value this build does not know falls back to a readable
/// form of the key, never to nothing.
abstract final class MeetExLabels {
  static String _fallback(String key) {
    final words = key.replaceAll('_', ' ');
    return words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);
  }

  static String km(AppLocalizations l10n, int km) => l10n.meetKmAway(km);

  static String mood(AppLocalizations l10n, String mood) => switch (mood) {
    'vibing' => l10n.meetMoodVibing,
    'bored' => l10n.meetMoodBored,
    'chill' => l10n.meetMoodChill,
    'adventurous' => l10n.meetMoodAdventurous,
    'happy' => l10n.meetMoodHappy,
    'hungry' => l10n.meetMoodHungry,
    'sporty' => l10n.meetMoodSporty,
    'romantic' => l10n.meetMoodRomantic,
    'naughty' => l10n.meetMoodNaughty,
    'date_night' => l10n.meetMoodDateNight,
    'looking_for_company' => l10n.meetMoodLookingForCompany,
    'night_out' => l10n.meetMoodNightOut,
    'flirty' => l10n.meetMoodFlirty,
    _ => _fallback(mood),
  };

  static String moodEmoji(String mood) => switch (mood) {
    'vibing' => '🎶',
    'bored' => '😐',
    'chill' => '😌',
    'adventurous' => '🧭',
    'happy' => '😊',
    'hungry' => '🍲',
    'sporty' => '⚽',
    'romantic' => '🌹',
    'naughty' => '😈',
    'date_night' => '🍷',
    'looking_for_company' => '🥂',
    'night_out' => '🌙',
    'flirty' => '😏',
    _ => '✨',
  };

  static String tag(AppLocalizations l10n, String tag) => switch (tag) {
    'new_here' => l10n.meetPillNew,
    'trending' => l10n.meetPillTrending,
    _ => _fallback(tag),
  };

  static String kids(AppLocalizations l10n, String v) => switch (v) {
    'have' => l10n.meetKidsHave,
    'want_someday' => l10n.meetKidsWantSomeday,
    'dont_want' => l10n.meetKidsDontWant,
    'not_sure' => l10n.meetKidsNotSure,
    _ => _fallback(v),
  };

  static String smoking(AppLocalizations l10n, String v) => switch (v) {
    'no' => l10n.meetSmokingNo,
    'sometimes' => l10n.meetSmokingSometimes,
    'yes' => l10n.meetSmokingYes,
    _ => _fallback(v),
  };

  static String drinking(AppLocalizations l10n, String v) => switch (v) {
    'no' => l10n.meetDrinkingNo,
    'socially' => l10n.meetDrinkingSocially,
    'yes' => l10n.meetDrinkingYes,
    _ => _fallback(v),
  };

  static String work(AppLocalizations l10n, String v) => switch (v) {
    'student' => l10n.meetWorkStudent,
    'employed' => l10n.meetWorkEmployed,
    'self_employed' => l10n.meetWorkSelfEmployed,
    'entrepreneur' => l10n.meetWorkEntrepreneur,
    'creative' => l10n.meetWorkCreative,
    'healthcare' => l10n.meetWorkHealthcare,
    'tech' => l10n.meetWorkTech,
    'trade' => l10n.meetWorkTrade,
    _ => l10n.meetBasicsOther,
  };

  static String education(AppLocalizations l10n, String v) => switch (v) {
    'secondary' => l10n.meetEducationSecondary,
    'high_school' => l10n.meetEducationHighSchool,
    'diploma' => l10n.meetEducationDiploma,
    'bachelors' => l10n.meetEducationBachelors,
    'masters' => l10n.meetEducationMasters,
    'doctorate' => l10n.meetEducationDoctorate,
    _ => l10n.meetBasicsOther,
  };

  static String ethnicity(AppLocalizations l10n, String v) => switch (v) {
    'black_african' => l10n.meetEthnicityBlackAfrican,
    'mixed' => l10n.meetEthnicityMixed,
    'arab' => l10n.meetEthnicityArab,
    'asian' => l10n.meetEthnicityAsian,
    'white' => l10n.meetEthnicityWhite,
    _ => l10n.meetBasicsOther,
  };

  static String zodiac(AppLocalizations l10n, String v) => switch (v) {
    'aries' => l10n.meetZodiacAries,
    'taurus' => l10n.meetZodiacTaurus,
    'gemini' => l10n.meetZodiacGemini,
    'cancer' => l10n.meetZodiacCancer,
    'leo' => l10n.meetZodiacLeo,
    'virgo' => l10n.meetZodiacVirgo,
    'libra' => l10n.meetZodiacLibra,
    'scorpio' => l10n.meetZodiacScorpio,
    'sagittarius' => l10n.meetZodiacSagittarius,
    'capricorn' => l10n.meetZodiacCapricorn,
    'aquarius' => l10n.meetZodiacAquarius,
    'pisces' => l10n.meetZodiacPisces,
    _ => _fallback(v),
  };

  static String zodiacSymbol(String v) => switch (v) {
    'aries' => '♈',
    'taurus' => '♉',
    'gemini' => '♊',
    'cancer' => '♋',
    'leo' => '♌',
    'virgo' => '♍',
    'libra' => '♎',
    'scorpio' => '♏',
    'sagittarius' => '♐',
    'capricorn' => '♑',
    'aquarius' => '♒',
    'pisces' => '♓',
    _ => '★',
  };

  /// Language names are written in the language itself, as pickers do.
  static String language(String code) => switch (code) {
    'en' => 'English',
    'fr' => 'Français',
    'pcm' => 'Naijá',
    'yo' => 'Yorùbá',
    'ig' => 'Igbo',
    'ha' => 'Hausa',
    'rw' => 'Kinyarwanda',
    'sw' => 'Kiswahili',
    'lg' => 'Luganda',
    'ar' => 'العربية',
    'pt' => 'Português',
    'es' => 'Español',
    'zh' => '中文',
    'de' => 'Deutsch',
    _ => code,
  };

  static String height(AppLocalizations l10n, int cm) => l10n.meetHeightCm(cm);

  static String theme(AppLocalizations l10n, String theme) => switch (theme) {
    'classic' => l10n.meetThemeClassic,
    'sunset' => l10n.meetThemeSunset,
    'ocean' => l10n.meetThemeOcean,
    'forest' => l10n.meetThemeForest,
    'midnight' => l10n.meetThemeMidnight,
    'rose' => l10n.meetThemeRose,
    _ => _fallback(theme),
  };

  static String tier(AppLocalizations l10n, MeetTier tier) => switch (tier) {
    MeetTier.premium => l10n.meetTierPremium,
    MeetTier.gold => l10n.meetTierGold,
    MeetTier.vip => l10n.meetTierVip,
  };

  static String gender(AppLocalizations l10n, MeetGender g) => switch (g) {
    MeetGender.woman => l10n.meetGenderWoman,
    MeetGender.man => l10n.meetGenderMan,
  };
}
