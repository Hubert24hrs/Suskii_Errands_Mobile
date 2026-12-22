import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'providers.dart';
import 'revenuecat_store.dart';

/// ---------------------------------------------------------------------------
/// Suskii Meet v5 (design §6.7). Each repository follows the session and
/// picks the gateway or the mock, like every other repository provider. The
/// screens read data through the providers below, never the repositories'
/// futures directly, so a refresh is one `ref.invalidate`.
/// ---------------------------------------------------------------------------

final meetAccessRepositoryProvider = Provider<MeetAccessRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetAccessRepository(gateway);
  return MockMeetAccessRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetProfileRepositoryProvider = Provider<MeetProfileRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetProfileRepository(gateway);
  return MockMeetProfileRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetDiscoveryRepositoryProvider = Provider<MeetDiscoveryRepository>((
  ref,
) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetDiscoveryRepository(gateway);
  return MockMeetDiscoveryRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetMatchRepositoryProvider = Provider<MeetMatchRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetMatchRepository(gateway);
  return MockMeetMatchRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetChatRepositoryProvider = Provider<MeetChatRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetChatRepository(gateway);
  return MockMeetChatRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetStatusRepositoryProvider = Provider<MeetStatusRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetStatusRepository(gateway);
  return MockMeetStatusRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetGameRepositoryProvider = Provider<MeetGameRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetGameRepository(gateway);
  return MockMeetGameRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final meetSafetyRepositoryProvider = Provider<MeetSafetyRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetSafetyRepository(gateway);
  return MockMeetSafetyRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Suskii Meet VIP, the server's side: standing, sync and the billing
/// reference.
final meetSubscriptionRepositoryProvider = Provider<MeetSubscriptionRepository>(
  (ref) {
    ref.watch(sessionUserIdProvider);
    final gateway = ref.watch(supabaseGatewayProvider);
    if (gateway != null) return SupabaseMeetSubscriptionRepository(gateway);
    return MockMeetSubscriptionRepository(
      ref.watch(mockDatabaseProvider),
      ref.watch(mockBehaviorProvider),
    );
  },
);

/// Explore and the tier perks (ADR-0036, ADR-0038).
final meetExploreRepositoryProvider = Provider<MeetExploreRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetExploreRepository(gateway);
  return MockMeetExploreRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// The device's app store. The fake on the mock backend; with a backend,
/// RevenueCat when this build carries the platform's public key, else a
/// store that is not available and refuses every call.
final subscriptionStoreProvider = Provider<SubscriptionStore>((ref) {
  if (ref.watch(supabaseGatewayProvider) == null) {
    return MockSubscriptionStore(ref.watch(mockDatabaseProvider));
  }
  final key = revenueCatKeyFor(
    ref.watch(appConfigProvider),
    defaultTargetPlatform,
  );
  if (key.isEmpty) return const UnavailableSubscriptionStore();
  return RevenueCatSubscriptionStore(key);
});

/// Who the store thinks is buying. The store customer is named by the
/// server's billing reference (`meet_billing_customer_ref`), never by an
/// email, phone or auth id: logged in after sign-in, logged out on
/// sign-out, and checked again before anything is bought, in case the
/// sign-in attempt failed.
class MeetBillingIdentity {
  MeetBillingIdentity(this._ref);

  final Ref _ref;

  /// The session user the store customer was logged in for.
  String? _user;
  Future<void>? _pending;

  SubscriptionStore get _store => _ref.read(subscriptionStoreProvider);

  /// Logs the store in for the signed-in person, once per session.
  Future<void> ensure() async {
    final user = _ref.read(sessionUserIdProvider);
    if (!_store.isAvailable || user == null || user.isEmpty) return;
    if (_user == user) return;
    final pending = _pending;
    if (pending != null) return pending;
    final run = () async {
      final customerRef = await _ref
          .read(meetSubscriptionRepositoryProvider)
          .customerRef();
      await _store.logIn(customerRef);
      _user = user;
    }();
    _pending = run;
    try {
      await run;
    } finally {
      _pending = null;
    }
  }

  Future<void> signedOut() async {
    if (_user == null) return;
    _user = null;
    if (_store.isAvailable) await _store.logOut();
  }
}

final meetBillingIdentityProvider = Provider<MeetBillingIdentity>(
  MeetBillingIdentity.new,
);

/// Follows the session for the store, as `PushNotificationsScope` does for
/// push: logs the store customer in on sign-in and out on sign-out. Errors
/// are swallowed here; the paywall calls [MeetBillingIdentity.ensure] again
/// before it shows a price.
class MeetBillingScope extends ConsumerStatefulWidget {
  const MeetBillingScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<MeetBillingScope> createState() => _MeetBillingScopeState();
}

class _MeetBillingScopeState extends ConsumerState<MeetBillingScope> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<String?>(sessionUserIdProvider, (previous, next) {
      final identity = ref.read(meetBillingIdentityProvider);
      if (previous != null && previous.isNotEmpty && next != previous) {
        unawaited(identity.signedOut().catchError((Object _) {}));
      }
      if (next != null && next.isNotEmpty && next != previous) {
        unawaited(identity.ensure().catchError((Object _) {}));
      }
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The caller's VIP standing, as the server sees it.
final meetSubscriptionProvider = FutureProvider.autoDispose<MeetSubscription>(
  (ref) => ref.watch(meetSubscriptionRepositoryProvider).getMySubscription(),
);

/// The store's current offering. Empty, without a store call, when this
/// build has no store key.
final meetVipOfferingProvider = FutureProvider.autoDispose<List<StorePackage>>((
  ref,
) async {
  final store = ref.watch(subscriptionStoreProvider);
  if (!store.isAvailable) return const <StorePackage>[];
  await ref.read(meetBillingIdentityProvider).ensure();
  return store.getOffering();
});

/// The tiers held and the perks they unlock, as the server sees them.
final meetEntitlementsProvider = FutureProvider.autoDispose<MeetEntitlements>(
  (ref) => ref.watch(meetSubscriptionRepositoryProvider).getMyEntitlements(),
);

/// Whether plans are on sale to this account (`meet.vip`). Without them the
/// router sends the paywall back to Discover, so nothing may lead there.
final meetPlansOnProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(meetAccessProvider).value?.has(MeetFeature.vip) ?? false,
);

/// Whether a button for one of the [MeetPerks] is worth drawing: there is a
/// plan to get it with, or this person holds it already.
final meetPerkInReachProvider = Provider.autoDispose.family<bool, String>(
  (ref, perk) =>
      ref.watch(meetPlansOnProvider) ||
      (ref.watch(meetEntitlementsProvider).value?.hasPerk(perk) ?? false),
);

/// One tier's offering (`premium`, `gold`, `vip`) or the `boosts` one.
/// Empty, without a store call, when this build has no store key.
final meetOfferingProvider = FutureProvider.autoDispose
    .family<List<StorePackage>, String>((ref, offeringId) async {
      final store = ref.watch(subscriptionStoreProvider);
      if (!store.isAvailable) return const <StorePackage>[];
      await ref.read(meetBillingIdentityProvider).ensure();
      return store.getOfferingById(offeringId);
    });

final meetActivityCountsProvider =
    FutureProvider.autoDispose<MeetActivityCounts>(
      (ref) => ref.watch(meetExploreRepositoryProvider).activityCounts(),
    );

final meetFeaturedProvider = FutureProvider.autoDispose<List<ExploreCard>>(
  (ref) => ref.watch(meetExploreRepositoryProvider).featured(),
);

/// The most the server answers in one go. It cannot go on from there, so
/// these two lists end with the hundredth person.
const int _meetMostPeople = 100;

final meetLikesReceivedProvider = FutureProvider.autoDispose<List<ExploreCard>>(
  (ref) => ref
      .watch(meetExploreRepositoryProvider)
      .likesReceived(limit: _meetMostPeople),
);

final meetVisitorsProvider = FutureProvider.autoDispose<List<ExploreCard>>(
  (ref) => ref
      .watch(meetExploreRepositoryProvider)
      .profileVisitors(limit: _meetMostPeople),
);

final meetBoostStatusProvider = FutureProvider.autoDispose<MeetBoostStatus>(
  (ref) => ref.watch(meetExploreRepositoryProvider).boostStatus(),
);

final meetMemberPrefsProvider = FutureProvider.autoDispose<MeetMemberPrefs>(
  (ref) => ref.watch(meetExploreRepositoryProvider).memberPrefs(),
);

final meetReachInboxProvider =
    FutureProvider.autoDispose<List<MeetReachRequest>>(
      (ref) => ref.watch(meetExploreRepositoryProvider).reachRequests(),
    );

final meetReachSentProvider =
    FutureProvider.autoDispose<List<MeetReachRequest>>(
      (ref) =>
          ref.watch(meetExploreRepositoryProvider).reachRequests(inbox: false),
    );

/// The people of an Explore tab, for the card stacks behind Home's chips.
final meetStackProvider = FutureProvider.autoDispose
    .family<ExplorePage, ExploreTab>(
      (ref, tab) =>
          ref.watch(meetExploreRepositoryProvider).explore(tab: tab, limit: 40),
    );

final meetAreaMapProvider = FutureProvider.autoDispose<List<MeetAreaCount>>(
  (ref) => ref.watch(meetExploreRepositoryProvider).areaMap(),
);

/// A member's full profile with presence, distance, basics and star signs.
final meetMemberDetailsProvider = FutureProvider.autoDispose
    .family<MeetMemberDetails, String>(
      (ref, id) => ref.watch(meetExploreRepositoryProvider).memberDetails(id),
    );

/// The caller's own basics, languages and mood: `meet_get_profile` on the
/// caller's own profile id. Null before there is a profile, or when the
/// server will not answer for one's own id.
final meetMyDetailsProvider = FutureProvider.autoDispose<MeetMemberDetails?>((
  ref,
) async {
  final id = (await ref.watch(meetAccessProvider.future)).profile?.id;
  if (id == null) return null;
  try {
    return await ref.watch(meetExploreRepositoryProvider).memberDetails(id);
  } on AppError {
    return null;
  }
});

/// How `SNetworkPhoto` reads a Meet photo: the gateway's authenticated object
/// fetch, per request (design §2.7). Null on the mock backend, which draws
/// the illustrated placeholders. A new session clears every decoded photo,
/// so one account's photos are never served to the next.
final meetPhotoLoaderProvider = Provider<MeetPhotoLoader?>((ref) {
  ref.watch(sessionUserIdProvider);
  ref.onDispose(MeetPhotoImage.clearCache);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway == null) return null;
  return SupabaseMeetMediaRepository(gateway).read;
});

/// Bumped whenever [meetAccessProvider] settles, so the router re-runs its
/// Meet redirects. A separate listenable (rather than a `ref.listen` in the
/// router's refresh provider) keeps Meet from being read at all until
/// somebody opens Meet: an errands session that never does makes no Meet
/// call.
final meetRouterRefreshProvider = Provider<ValueNotifier<int>>((ref) {
  final notifier = ValueNotifier<int>(0);
  ref.onDispose(notifier.dispose);
  return notifier;
});

/// `meet_get_state`: whether Meet v5 is on for this account, eligibility,
/// guidelines, the profile summary, restrictions and the badges. Drives the
/// router. Re-read every 60 s while a Meet screen is open ([meetPollProvider])
/// and after every action that changes it (check-in, onboarding, delete).
final meetAccessProvider = FutureProvider<MeetState>((ref) async {
  ref.watch(sessionUserIdProvider);
  final refresh = ref.read(meetRouterRefreshProvider);
  try {
    return await ref.watch(meetAccessRepositoryProvider).getState();
  } finally {
    // After the provider has taken the new value, not before: the router
    // reads it in its redirect. A zero-length timer runs once the
    // completion's microtasks have.
    Timer(Duration.zero, () => refresh.value++);
  }
});

/// Re-reads [meetAccessProvider] every 60 s while Meet v5 is on, for as long
/// as something watches this: `MeetFrame`, which every Meet screen sits in.
/// Back in errands nothing does, so nothing polls `meet_get_state` there.
final meetPollProvider = Provider.autoDispose<void>((ref) {
  final timer = Timer.periodic(const Duration(seconds: 60), (_) {
    if (ref.read(meetAccessProvider).value?.v5 ?? false) {
      ref.invalidate(meetAccessProvider);
    }
  });
  ref.onDispose(timer.cancel);
});

/// The caller's own profile, photos, prompts, preferences and privacy.
final meetMyProfileProvider = FutureProvider.autoDispose<MeetMyProfile>(
  (ref) => ref.watch(meetProfileRepositoryProvider).getMyProfile(),
);

/// Today's finite set of faces.
final meetDailySetProvider = FutureProvider.autoDispose<List<DiscoveryCard>>(
  (ref) => ref.watch(meetDiscoveryRepositoryProvider).dailySet(),
);

/// The last Rewind, wherever it was pressed (Home or Activity). Home
/// listens and puts the card back in front of its deck.
class MeetLastRewind extends Notifier<MeetRewindResult?> {
  @override
  MeetRewindResult? build() => null;

  void publish(MeetRewindResult result) => state = result;
}

final meetLastRewindProvider =
    NotifierProvider<MeetLastRewind, MeetRewindResult?>(MeetLastRewind.new);

/// A full card, for the profile view.
final meetProfileProvider = FutureProvider.autoDispose
    .family<DiscoveryCard, String>(
      (ref, id) => ref.watch(meetProfileRepositoryProvider).getProfile(id),
    );

final meetNearbyProvider = FutureProvider.autoDispose
    .family<NearbyPage, DistanceBand?>(
      (ref, band) =>
          ref.watch(meetDiscoveryRepositoryProvider).nearby(band: band),
    );

final meetLikesProvider = FutureProvider.autoDispose<LikesSummary>(
  (ref) => ref.watch(meetDiscoveryRepositoryProvider).likesSummary(),
);

final meetMatchesProvider = FutureProvider.autoDispose<List<MeetMatch>>(
  (ref) => ref.watch(meetMatchRepositoryProvider).matches(),
);

/// How many chats the list reads. It asks for more as its end comes near.
class MeetChatsShown extends Notifier<int> {
  static const int step = 30;

  @override
  int build() => step;

  void more() => state += step;
}

final meetChatsShownProvider =
    NotifierProvider.autoDispose<MeetChatsShown, int>(MeetChatsShown.new);

final meetConversationsProvider =
    StreamProvider.autoDispose<List<MeetConversation>>(
      (ref) => ref
          .watch(meetChatRepositoryProvider)
          .watchConversations(limit: ref.watch(meetChatsShownProvider)),
    );

/// Who the chat [id] is with: from the list, or from the matches when the
/// list has not come that far. Every open chat has a match, one that began
/// as a message request too.
final meetChatPeerProvider = Provider.autoDispose.family<MeetCardLite?, String>(
  (ref, id) {
    final listed = ref
        .watch(meetConversationsProvider)
        .value
        ?.where((c) => c.conversationId == id)
        .firstOrNull;
    if (listed != null) return listed.profile;
    return ref
        .watch(meetMatchesProvider)
        .value
        ?.where((m) => m.conversationId == id)
        .firstOrNull
        ?.profile;
  },
);

final meetMessagesProvider = StreamProvider.autoDispose
    .family<MeetMessagePage, String>(
      (ref, id) => ref.watch(meetChatRepositoryProvider).watchMessages(id),
    );

final meetStatusRingProvider =
    FutureProvider.autoDispose<List<StatusRingEntry>>(
      (ref) => ref.watch(meetStatusRepositoryProvider).ring(),
    );

final meetGameCatalogueProvider = FutureProvider.autoDispose<List<MeetGame>>(
  (ref) => ref.watch(meetGameRepositoryProvider).catalogue(),
);

/// Live while the round waits, so the reveal arrives on a screen held open.
final meetRoundProvider = StreamProvider.autoDispose.family<GameRound, String>(
  (ref, id) => ref.watch(meetGameRepositoryProvider).watchRound(id),
);

final meetDailyQuestionProvider = FutureProvider.autoDispose<DailyQuestion?>(
  (ref) => ref.watch(meetGameRepositoryProvider).dailyQuestion(),
);

final meetEndedChatsProvider = FutureProvider.autoDispose<List<MeetEndedChat>>(
  (ref) => ref.watch(meetSafetyRepositoryProvider).endedChats(),
);

final meetBlockedProvider = FutureProvider.autoDispose<List<BlockedProfile>>(
  (ref) => ref.watch(meetSafetyRepositoryProvider).blockedProfiles(),
);

/// The same by profile id, for a page that keeps a list of its own.
final meetBlockedIdsProvider = Provider.autoDispose<Set<String>>(
  (ref) => <String>{
    for (final b
        in ref.watch(meetBlockedProvider).value ?? const <BlockedProfile>[])
      b.profileId,
  },
);

/// Nothing announces a new notice, so they are read again whenever Meet's
/// state is: once a minute while a Meet screen is open.
final _meetNoticesProvider = FutureProvider.autoDispose<List<AppNotification>>((
  ref,
) async {
  await ref.watch(meetAccessProvider.future);
  return ref.watch(meetSafetyRepositoryProvider).accountNotices();
});

/// The notices put away on this phone, by id. Kept here rather than marked
/// read on the server, which can only mark everything up to one of them,
/// errands included.
class MeetNoticesPutAway extends Notifier<Set<String>> {
  static const String _key = 'meet_notices_put_away';

  @override
  Set<String> build() => <String>{
    ...?ref.watch(sharedPreferencesProvider).getStringList(_key),
  };

  Future<void> add(String id) async {
    state = <String>{...state, id};
    await ref
        .read(sharedPreferencesProvider)
        .setStringList(_key, state.toList());
  }
}

final meetNoticesPutAwayProvider =
    NotifierProvider<MeetNoticesPutAway, Set<String>>(MeetNoticesPutAway.new);

/// The newest notice with this [title], unless it was read or put away.
AppNotification? _newestNotice(Ref ref, String title) {
  final putAway = ref.watch(meetNoticesPutAwayProvider);
  final n = ref
      .watch(_meetNoticesProvider)
      .value
      ?.where((n) => n.title == title)
      .firstOrNull;
  return n == null || n.read || putAway.contains(n.id) ? null : n;
}

/// The refusal of the member's last photo verification: until they send
/// another selfie, put it away, or are verified.
final meetVerificationRefusedProvider = Provider.autoDispose<AppNotification?>((
  ref,
) {
  final last = _newestNotice(ref, 'notification.meet.verification.title');
  final me = ref.watch(meetMyProfileProvider).value;
  if (me == null || (me.profile?.verified ?? false)) return null;
  return last?.body == 'notification.meet.verification.rejected' ? last : null;
});

/// What the safety team decided about the member and no other screen says in
/// words (finding M7): the newest warning, the newest review of something
/// they shared, and a photo verification that was not approved.
final meetAccountNoticesProvider = Provider.autoDispose<List<AppNotification>>(
  (ref) => <AppNotification>[
    ?_newestNotice(ref, 'notification.meet.warning.title'),
    ?_newestNotice(ref, 'notification.meet.review.title'),
    ?ref.watch(meetVerificationRefusedProvider),
  ],
);

/// Data saver: thumbs and the primary photo only until a tap (design §8.5).
/// A per-device preference, so it lives in shared preferences.
class MeetDataSaver extends Notifier<bool> {
  static const String _key = 'meet_data_saver';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? false;

  Future<void> set(bool value) async {
    state = value;
    await ref.read(sharedPreferencesProvider).setBool(_key, value);
  }
}

final meetDataSaverProvider = NotifierProvider<MeetDataSaver, bool>(
  MeetDataSaver.new,
);

/// The local calendar day, for the intents that are once a day.
String meetLocalDate(DateTime now) {
  final d = now.toLocal();
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
