import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'providers.dart';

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

final meetConversationsProvider =
    StreamProvider.autoDispose<List<MeetConversation>>(
      (ref) => ref.watch(meetChatRepositoryProvider).watchConversations(),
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

final meetRoundProvider = FutureProvider.autoDispose.family<GameRound, String>(
  (ref, id) => ref.watch(meetGameRepositoryProvider).round(id),
);

final meetDailyQuestionProvider = FutureProvider.autoDispose<DailyQuestion?>(
  (ref) => ref.watch(meetGameRepositoryProvider).dailyQuestion(),
);

final meetBlockedProvider = FutureProvider.autoDispose<List<BlockedProfile>>(
  (ref) => ref.watch(meetSafetyRepositoryProvider).blockedProfiles(),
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
