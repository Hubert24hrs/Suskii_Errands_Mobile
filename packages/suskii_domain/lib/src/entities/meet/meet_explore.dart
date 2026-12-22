import 'discovery.dart';
import 'meet_profile.dart';

/// Suskii Meet Explore and the tier perks (ADR-0036, ADR-0038): the wire
/// shapes of `meet_explore`, `meet_featured`, `meet_activity_counts`, the
/// likers and visitors lists, boosts, rewind, member preferences, direct
/// requests, basics and moods. Plain classes with hand-written decoders, so
/// none of them needs code generation; unknown keys are ignored and unknown
/// enum values parse as null, as the freezed entities do.

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v) : null;

int? _int(Object? v) => v is num ? v.toInt() : null;

List<String> _strings(Object? v) => <String>[
  for (final s in (v is List ? v : const <Object?>[]))
    if (s is String) s,
];

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

List<Map<String, dynamic>> _maps(Object? v) => <Map<String, dynamic>>[
  for (final row in (v is List ? v : const <Object?>[]))
    if (row is Map) Map<String, dynamic>.from(row),
];

MeetIntent? meetIntentFromWire(Object? wire) => switch (wire) {
  'love' => MeetIntent.love,
  'friendship' => MeetIntent.friendship,
  'hangout' => MeetIntent.hangout,
  'open' => MeetIntent.open,
  _ => null,
};

ActivityBand? meetActivityFromWire(Object? wire) => switch (wire) {
  'today' => ActivityBand.today,
  'this_week' => ActivityBand.thisWeek,
  _ => null,
};

MeetPhotoRef? _photo(Object? v) {
  final m = _map(v);
  if (m == null || m['photo_id'] is! String || m['thumb_path'] is! String) {
    return null;
  }
  return MeetPhotoRef.fromJson(m);
}

/// The tabs `meet_explore` takes.
enum ExploreTab {
  nearby('nearby'),
  online('online'),
  popular('popular'),
  newHere('new_here'),
  sameGoal('same_goal');

  const ExploreTab(this.wire);
  final String wire;
}

/// One person in Explore, the Featured row, the likers or the visitors.
/// The `explore` shape fills every field; the `lite` shape (likers,
/// visitors, featured, request senders) leaves area, intent, bio, photos
/// and tags empty. Distance is whole kilometres, never under 1.
class ExploreCard {
  const ExploreCard({
    required this.profileId,
    required this.firstName,
    this.age,
    this.verified = false,
    this.photo,
    this.vip = false,
    this.online = false,
    this.km,
    this.mood,
    this.areaLabel,
    this.active,
    this.intent,
    this.bio,
    this.photos = const <MeetPhotoRef>[],
    this.tags = const <String>[],
    this.at,
    this.superInterest = false,
  });

  factory ExploreCard.fromJson(Map<String, dynamic> json) => ExploreCard(
    profileId: json['profile_id'] as String? ?? '',
    firstName: json['first_name'] as String? ?? '',
    age: _int(json['age']),
    verified: json['verified'] == true,
    photo: _photo(json['photo']),
    vip: json['vip'] == true,
    online: json['online'] == true,
    km: _int(json['km']),
    mood: json['mood'] as String?,
    areaLabel: json['area_label'] as String?,
    active: meetActivityFromWire(json['active']),
    intent: meetIntentFromWire(json['intent']),
    bio: json['bio'] as String?,
    photos: <MeetPhotoRef>[for (final p in _maps(json['photos'])) ?_photo(p)],
    tags: _strings(json['tags']),
    at: _time(json['liked_at']) ?? _time(json['visited_at']),
    superInterest: json['super_interest'] == true,
  );

  final String profileId;
  final String firstName;
  final int? age;
  final bool verified;
  final MeetPhotoRef? photo;
  final bool vip;
  final bool online;
  final int? km;
  final String? mood;
  final String? areaLabel;
  final ActivityBand? active;
  final MeetIntent? intent;
  final String? bio;
  final List<MeetPhotoRef> photos;

  /// `new_here`, `trending`.
  final List<String> tags;

  /// When they liked or visited (the likers and visitors lists only).
  final DateTime? at;

  /// A like that was a super interest (the likers list only).
  final bool superInterest;

  /// The photo for a small tile: the first of [photos], else [photo].
  String? get thumbPath => photos.firstOrNull?.thumbPath ?? photo?.thumbPath;

  bool hasTag(String tag) => tags.contains(tag);
}

/// An area of the caller's pool, for Explore's section headers.
class ExploreArea {
  const ExploreArea({
    required this.areaLabel,
    required this.cityCode,
    required this.count,
  });

  factory ExploreArea.fromJson(Map<String, dynamic> json) => ExploreArea(
    areaLabel: json['area_label'] as String? ?? '',
    cityCode: json['city_code'] as String? ?? '',
    count: _int(json['count']) ?? 0,
  );

  final String areaLabel;
  final String cityCode;
  final int count;
}

/// One `meet_explore` call. [nextOffset] null is the end of the tab;
/// [refreshesAt] set means the member's daily cap is reached.
class ExplorePage {
  const ExplorePage({
    this.spotlight = const <ExploreCard>[],
    this.items = const <ExploreCard>[],
    this.nextOffset,
    this.refreshesAt,
    this.areas = const <ExploreArea>[],
  });

  factory ExplorePage.fromJson(Map<String, dynamic> json) => ExplorePage(
    spotlight: <ExploreCard>[
      for (final c in _maps(json['spotlight'])) ExploreCard.fromJson(c),
    ],
    items: <ExploreCard>[
      for (final c in _maps(json['items'])) ExploreCard.fromJson(c),
    ],
    nextOffset: _int(json['next_offset']),
    refreshesAt: _time(json['refreshes_at']),
    areas: <ExploreArea>[
      for (final a in _maps(json['areas'])) ExploreArea.fromJson(a),
    ],
  );

  final List<ExploreCard> spotlight;
  final List<ExploreCard> items;
  final int? nextOffset;
  final DateTime? refreshesAt;
  final List<ExploreArea> areas;
}

/// `meet_activity_counts()`: free for everybody; listing likers and
/// visitors stays with their perks.
class MeetActivityCounts {
  const MeetActivityCounts({
    this.likes = 0,
    this.matches = 0,
    this.views = 0,
    this.canSeeLikes = false,
    this.canSeeViews = false,
  });

  factory MeetActivityCounts.fromJson(Map<String, dynamic> json) =>
      MeetActivityCounts(
        likes: _int(json['likes']) ?? 0,
        matches: _int(json['matches']) ?? 0,
        views: _int(json['views']) ?? 0,
        canSeeLikes: json['can_see_likes'] == true,
        canSeeViews: json['can_see_views'] == true,
      );

  final int likes;
  final int matches;
  final int views;
  final bool canSeeLikes;
  final bool canSeeViews;
}

/// `meet_boost_status()`.
class MeetBoostStatus {
  const MeetBoostStatus({
    this.hasPerk = false,
    this.activeUntil,
    this.nextFreeAt,
    this.minutes = 30,
    this.paidEnabled = false,
  });

  factory MeetBoostStatus.fromJson(Map<String, dynamic> json) =>
      MeetBoostStatus(
        hasPerk: json['has_perk'] == true,
        activeUntil: _time(json['active_until']),
        nextFreeAt: _time(json['next_free_at']),
        minutes: _int(json['minutes']) ?? 30,
        paidEnabled: json['paid_enabled'] == true,
      );

  final bool hasPerk;

  /// A boost is running until then.
  final DateTime? activeUntil;

  /// The next free weekly boost; null when one is available now.
  final DateTime? nextFreeAt;
  final int minutes;

  /// The server credits paid boosts for this person (ADR-0047). The sheet
  /// sells one only when this holds and the store offers a package.
  final bool paidEnabled;

  bool activeAt(DateTime now) =>
      activeUntil != null && activeUntil!.isAfter(now);

  /// Gold, nothing running, and this week's free boost unused.
  bool freeAvailableAt(DateTime now) =>
      hasPerk &&
      !activeAt(now) &&
      (nextFreeAt == null || !nextFreeAt!.isAfter(now));
}

/// What `meet-subscription` `boost_sync` made of a paid boost (ADR-0047).
enum MeetBoostSyncOutcome {
  /// The server credited it (now, or before this call).
  credited,

  /// The store refunded it.
  refunded,

  /// Paid for but not credited (no Meet profile, or a sandbox purchase the
  /// server does not accept); support can see it.
  notCredited,

  /// Not confirmed yet: the webhook credits it when RevenueCat has it.
  pending;

  static MeetBoostSyncOutcome fromWire(Object? wire) => switch (wire) {
    'credited' => credited,
    'refunded' => refunded,
    'not_credited' => notCredited,
    _ => pending,
  };
}

/// `meet_boost`.
class MeetBoostResult {
  const MeetBoostResult({required this.boostId, required this.endsAt});

  factory MeetBoostResult.fromJson(Map<String, dynamic> json) =>
      MeetBoostResult(
        boostId: json['boost_id'] as String? ?? '',
        endsAt: _time(json['ends_at']) ?? DateTime.now().toUtc(),
      );

  final String boostId;
  final DateTime endsAt;
}

/// `meet_rewind`: the passed person, and their card when they may still be
/// seen.
class MeetRewindResult {
  const MeetRewindResult({required this.profileId, this.card});

  factory MeetRewindResult.fromJson(Map<String, dynamic> json) {
    final card = _map(json['card']);
    return MeetRewindResult(
      profileId: json['profile_id'] as String? ?? '',
      card: card == null ? null : DiscoveryCard.fromJson(card),
    );
  }

  final String profileId;
  final DiscoveryCard? card;
}

/// `meet_member_prefs()`. The first three are free (D6); a theme other than
/// `classic` needs `chat_themes`, and [effectiveTheme] lapses to `classic`
/// when the perk does.
class MeetMemberPrefs {
  const MeetMemberPrefs({
    this.browsePrivately = false,
    this.showVipBadge = true,
    this.allowRequests = true,
    this.chatTheme = 'classic',
    this.effectiveTheme = 'classic',
    this.themes = const <String>['classic'],
  });

  factory MeetMemberPrefs.fromJson(Map<String, dynamic> json) {
    final themes = _strings(json['themes']);
    return MeetMemberPrefs(
      browsePrivately: json['browse_privately'] == true,
      showVipBadge: json['show_vip_badge'] != false,
      allowRequests: json['allow_requests'] != false,
      chatTheme: json['chat_theme'] as String? ?? 'classic',
      effectiveTheme: json['effective_theme'] as String? ?? 'classic',
      themes: themes.isEmpty ? const <String>['classic'] : themes,
    );
  }

  final bool browsePrivately;
  final bool showVipBadge;
  final bool allowRequests;
  final String chatTheme;
  final String effectiveTheme;
  final List<String> themes;
}

/// What `meet_set_member_prefs` changes: absent keys are left alone.
class MeetMemberPrefsPatch {
  const MeetMemberPrefsPatch({
    this.browsePrivately,
    this.showVipBadge,
    this.allowRequests,
    this.chatTheme,
  });

  final bool? browsePrivately;
  final bool? showVipBadge;
  final bool? allowRequests;
  final String? chatTheme;

  Map<String, Object> toJson() => <String, Object>{
    'browse_privately': ?browsePrivately,
    'show_vip_badge': ?showVipBadge,
    'allow_requests': ?allowRequests,
    'chat_theme': ?chatTheme,
  };
}

/// A direct request (Premium): a screened note to somebody, accepted into a
/// conversation or declined.
class MeetReachRequest {
  const MeetReachRequest({
    required this.requestId,
    required this.message,
    required this.status,
    this.createdAt,
    this.expiresAt,
    this.conversationId,
    this.profile,
  });

  factory MeetReachRequest.fromJson(Map<String, dynamic> json) {
    final profile = _map(json['profile']);
    return MeetReachRequest(
      requestId: json['request_id'] as String? ?? '',
      message: json['message'] as String? ?? '',
      status: json['status'] as String? ?? 'pending',
      createdAt: _time(json['created_at']),
      expiresAt: _time(json['expires_at']),
      conversationId: json['conversation_id'] as String?,
      profile: profile == null ? null : ExploreCard.fromJson(profile),
    );
  }

  final String requestId;
  final String message;

  /// `pending`, and in the sent box also `accepted`, `not_accepted` or
  /// `expired`.
  final String status;
  final DateTime? createdAt;
  final DateTime? expiresAt;
  final String? conversationId;

  /// Null in the sent box when the recipient can no longer be seen.
  final ExploreCard? profile;
}

/// `meet_send_reach_request`: a note the screen refused is
/// `status: 'blocked'` with a category, never an error (D24).
class MeetReachSendResult {
  const MeetReachSendResult({
    required this.status,
    this.requestId,
    this.reason,
    this.restrictedUntil,
  });

  factory MeetReachSendResult.fromJson(Map<String, dynamic> json) =>
      MeetReachSendResult(
        status: json['status'] as String? ?? 'sent',
        requestId: json['request_id'] as String?,
        reason: json['reason'] as String?,
        restrictedUntil: _time(json['restricted_until']),
      );

  final String status;
  final String? requestId;
  final String? reason;
  final DateTime? restrictedUntil;

  bool get sent => status == 'sent';
}

/// The optional profile basics. Every field is the owner's own choice; a
/// null is "not said". Ethnicity is stored only with the sensitive-data
/// consent.
class MeetBasics {
  const MeetBasics({
    this.heightCm,
    this.kids,
    this.smoking,
    this.drinking,
    this.work,
    this.education,
    this.ethnicity,
    this.zodiac,
  });

  factory MeetBasics.fromJson(Map<String, dynamic>? json) => json == null
      ? const MeetBasics()
      : MeetBasics(
          heightCm: _int(json['height_cm']),
          kids: json['kids'] as String?,
          smoking: json['smoking'] as String?,
          drinking: json['drinking'] as String?,
          work: json['work'] as String?,
          education: json['education'] as String?,
          ethnicity: json['ethnicity'] as String?,
          zodiac: json['zodiac'] as String?,
        );

  static const List<String> kidsValues = <String>[
    'have',
    'want_someday',
    'dont_want',
    'not_sure',
  ];
  static const List<String> smokingValues = <String>['no', 'sometimes', 'yes'];
  static const List<String> drinkingValues = <String>['no', 'socially', 'yes'];
  static const List<String> workValues = <String>[
    'student',
    'employed',
    'self_employed',
    'entrepreneur',
    'creative',
    'healthcare',
    'tech',
    'trade',
    'other',
  ];
  static const List<String> educationValues = <String>[
    'secondary',
    'high_school',
    'diploma',
    'bachelors',
    'masters',
    'doctorate',
    'other',
  ];
  static const List<String> ethnicityValues = <String>[
    'black_african',
    'mixed',
    'arab',
    'asian',
    'white',
    'other',
  ];
  static const List<String> zodiacValues = <String>[
    'aries',
    'taurus',
    'gemini',
    'cancer',
    'leo',
    'virgo',
    'libra',
    'scorpio',
    'sagittarius',
    'capricorn',
    'aquarius',
    'pisces',
  ];
  static const List<String> languageValues = <String>[
    'en',
    'fr',
    'pcm',
    'yo',
    'ig',
    'ha',
    'rw',
    'sw',
    'lg',
    'ar',
    'pt',
    'es',
    'zh',
    'de',
  ];
  static const int minHeightCm = 120;
  static const int maxHeightCm = 230;
  static const int maxLanguages = 6;

  final int? heightCm;
  final String? kids;
  final String? smoking;
  final String? drinking;
  final String? work;
  final String? education;
  final String? ethnicity;
  final String? zodiac;

  bool get isEmpty =>
      heightCm == null &&
      kids == null &&
      smoking == null &&
      drinking == null &&
      work == null &&
      education == null &&
      ethnicity == null &&
      zodiac == null;

  /// Every field, a null clearing it (`meet_set_basics` leaves absent keys
  /// alone and clears a JSON null).
  Map<String, Object?> toJson() => <String, Object?>{
    'height_cm': heightCm,
    'kids': kids,
    'smoking': smoking,
    'drinking': drinking,
    'work': work,
    'education': education,
    'ethnicity': ethnicity,
    'zodiac': zodiac,
  };

  /// Only the fields that differ from [before], a null clearing one. With
  /// [before] unknown, only what is set: a profile that failed to load is
  /// never wiped by saving over it.
  Map<String, Object?> toJsonChangedFrom(MeetBasics? before) {
    final was = before?.toJson();
    return <String, Object?>{
      for (final e in toJson().entries)
        if (was == null ? e.value != null : e.value != was[e.key])
          e.key: e.value,
    };
  }
}

/// A direct request already between the caller and a member they are
/// looking at, as `meet_get_profile` reports it.
enum MeetReachState {
  /// The caller's request is waiting for an answer.
  sent,

  /// The member's request to the caller is waiting for one.
  received,

  /// The member recently turned the caller's last request down.
  notAccepted;

  static MeetReachState? fromWire(Object? wire) => switch (wire) {
    'sent' => sent,
    'received' => received,
    'not_accepted' => notAccepted,
    _ => null,
  };
}

/// A member's full profile as `meet_get_profile` answers it: the
/// [DiscoveryCard] plus presence, distance, mood, the VIP badge, basics,
/// languages and both star signs, and what is already between the two.
class MeetMemberDetails {
  const MeetMemberDetails({
    required this.card,
    this.online = false,
    this.km,
    this.mood,
    this.vip = false,
    this.basics = const MeetBasics(),
    this.languages = const <String>[],
    this.zodiac,
    this.viewerZodiac,
    this.conversationId,
    this.reach,
  });

  factory MeetMemberDetails.fromJson(Map<String, dynamic> json) =>
      MeetMemberDetails(
        card: DiscoveryCard.fromJson(json),
        online: json['online'] == true,
        km: _int(json['km']),
        mood: json['mood'] as String?,
        vip: json['vip'] == true,
        basics: MeetBasics.fromJson(_map(json['basics'])),
        languages: _strings(json['languages']),
        zodiac: json['zodiac'] as String?,
        viewerZodiac: json['viewer_zodiac'] as String?,
        conversationId: json['conversation_id'] as String?,
        reach: MeetReachState.fromWire(json['reach']),
      );

  final DiscoveryCard card;
  final bool online;
  final int? km;
  final String? mood;
  final bool vip;
  final MeetBasics basics;
  final List<String> languages;
  final String? zodiac;
  final String? viewerZodiac;

  /// The open chat the two already share, if any.
  final String? conversationId;

  /// A request either way, or the caller's last one turned down; null when
  /// there is none.
  final MeetReachState? reach;
}

/// `meet_set_mood`: today's mood and when it lapses.
class MeetMoodResult {
  const MeetMoodResult({this.mood, this.until});

  factory MeetMoodResult.fromJson(Map<String, dynamic> json) => MeetMoodResult(
    mood: json['mood'] as String?,
    until: _time(json['until']),
  );

  final String? mood;
  final DateTime? until;
}

/// One city of `meet_area_map()` (Gold): a count at the city's public
/// centre, never a person's position.
class MeetAreaCount {
  const MeetAreaCount({
    required this.cityCode,
    required this.areaLabel,
    required this.count,
    this.lat,
    this.lng,
  });

  factory MeetAreaCount.fromJson(Map<String, dynamic> json) => MeetAreaCount(
    cityCode: json['city_code'] as String? ?? '',
    areaLabel: json['area_label'] as String? ?? '',
    count: _int(json['count']) ?? 0,
    lat: (json['lat'] as num?)?.toDouble(),
    lng: (json['lng'] as num?)?.toDouble(),
  );

  final String cityCode;
  final String areaLabel;
  final int count;
  final double? lat;
  final double? lng;
}

/// The moods `meet.moods` lists by default (remote config can change it).
const List<String> kMeetMoods = <String>[
  'vibing',
  'bored',
  'chill',
  'adventurous',
  'happy',
  'hungry',
  'sporty',
  'romantic',
  'naughty',
  'date_night',
  'looking_for_company',
  'night_out',
  'flirty',
];

/// The three tiers sold in the store, cheapest first.
enum MeetTier {
  premium('premium'),
  gold('gold'),
  vip('vip');

  const MeetTier(this.wire);
  final String wire;

  static MeetTier? fromWire(Object? wire) =>
      MeetTier.values.where((t) => t.wire == wire).firstOrNull;
}

/// Perk names as the server asks them (`private.meet_has_perk`).
abstract final class MeetPerks {
  static const String moreLikes = 'more_likes';
  static const String adFree = 'ad_free';
  static const String moreChats = 'more_chats';
  static const String profileVisitors = 'profile_visitors';
  static const String directRequests = 'direct_requests';
  static const String unlimitedChats = 'unlimited_chats';
  static const String seeLikes = 'see_likes';
  static const String rewind = 'rewind';
  static const String extraTabs = 'extra_tabs';
  static const String fullMap = 'full_map';
  static const String weeklyBoost = 'weekly_boost';
  static const String priorityVisibility = 'priority_visibility';
  static const String vipBadge = 'vip_badge';
  static const String chatThemes = 'chat_themes';
  static const String readReceipts = 'read_receipts';

  static const List<String> premium = <String>[
    moreLikes,
    adFree,
    moreChats,
    profileVisitors,
    directRequests,
  ];
  static const List<String> gold = <String>[
    unlimitedChats,
    seeLikes,
    rewind,
    extraTabs,
    fullMap,
    weeklyBoost,
  ];
  static const List<String> vip = <String>[
    priorityVisibility,
    vipBadge,
    chatThemes,
    readReceipts,
  ];

  /// The cheapest tier that carries [perk], for opening the paywall on the
  /// right tab when the server answers ERR_MEET_PERK_REQUIRED. Null for a
  /// perk this build does not know.
  static MeetTier? tierFor(String? perk) {
    if (premium.contains(perk)) return MeetTier.premium;
    if (gold.contains(perk)) return MeetTier.gold;
    if (vip.contains(perk)) return MeetTier.vip;
    return null;
  }
}

/// One held (or lapsed) subscription in `my_meet_entitlements()`.
class MeetEntitlementSubscription {
  const MeetEntitlementSubscription({
    required this.entitlement,
    this.active = false,
    this.status,
    this.store,
    this.productId,
    this.currentPeriodEndsAt,
    this.willRenew,
  });

  factory MeetEntitlementSubscription.fromJson(Map<String, dynamic> json) =>
      MeetEntitlementSubscription(
        entitlement: json['entitlement'] as String? ?? '',
        active: json['active'] == true,
        status: json['status'] as String?,
        store: json['store'] as String?,
        productId: json['product_id'] as String?,
        currentPeriodEndsAt: _time(json['current_period_ends_at']),
        willRenew: json['will_renew'] as bool?,
      );

  final String entitlement;
  final bool active;
  final String? status;
  final String? store;
  final String? productId;
  final DateTime? currentPeriodEndsAt;
  final bool? willRenew;
}

/// `my_meet_entitlements()`: what is held, what it unlocks, and per
/// subscription its period and renewal. The server decides the perks.
class MeetEntitlements {
  const MeetEntitlements({
    this.entitlements = const <String>[],
    this.perks = const <String>[],
    this.subscriptions = const <MeetEntitlementSubscription>[],
  });

  factory MeetEntitlements.fromJson(Map<String, dynamic> json) =>
      MeetEntitlements(
        entitlements: _strings(json['entitlements']),
        perks: _strings(json['perks']),
        subscriptions: <MeetEntitlementSubscription>[
          for (final s in _maps(json['subscriptions']))
            MeetEntitlementSubscription.fromJson(s),
        ],
      );

  static const MeetEntitlements none = MeetEntitlements();

  final List<String> entitlements;
  final List<String> perks;
  final List<MeetEntitlementSubscription> subscriptions;

  bool hasPerk(String perk) => perks.contains(perk);

  bool holds(MeetTier tier) => entitlements.contains(tier.wire);

  /// The highest tier held, or null.
  MeetTier? get topTier {
    for (final t in MeetTier.values.reversed) {
      if (holds(t)) return t;
    }
    return null;
  }

  MeetEntitlementSubscription? subscriptionFor(MeetTier tier) =>
      subscriptions.where((s) => s.entitlement == tier.wire).firstOrNull;

  /// The one a store goes on charging for, which nothing done in the app
  /// stops: not one that was cancelled and runs to its end.
  MeetEntitlementSubscription? get renewing =>
      subscriptions.where((s) => s.willRenew ?? s.active).firstOrNull;
}
