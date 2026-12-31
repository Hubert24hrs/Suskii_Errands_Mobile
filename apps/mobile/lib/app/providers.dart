import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart' show SHolidaySeason;
import 'package:suskii_domain/suskii_domain.dart';

import 'livekit_call_adapter.dart';
import 'preferences.dart';
import 'social_sign_in.dart';

export 'preferences.dart';

/// ---------------------------------------------------------------------------
/// Dependency injection. Screens depend ONLY on the repository interfaces from
/// suskii_domain. When the flavor carries Supabase credentials (M9), providers
/// bind to the Supabase implementations module by module; everything not yet
/// wired stays on the mock implementations — screens do not change.
/// ---------------------------------------------------------------------------

final appConfigProvider = Provider<AppConfig>(
  (ref) => AppConfig.fromEnvironment(),
);

final loggerProvider = Provider<AppLogger>((ref) => const ConsoleAppLogger());

/// "1.2.0 (42)", from the platform (pubspec version + build number). The
/// default is for tests; `main()` overrides it.
final appVersionProvider = Provider<String>((ref) => '0.0.0 (0)');

/// Whether the logo wears its Christmas hat: in season, by the device's
/// calendar. Tests pin it off, so no screenshot depends on the day it ran.
final holidayHatProvider = Provider<bool>(
  (ref) => SHolidaySeason.contains(clock.now()),
);

/// Motion that is only decoration, such as the stickers pouring into the
/// Suskii Meet banner. Tests pin it off, so a screenshot never depends on
/// where a particle simulation happened to be.
final decorativeMotionProvider = Provider<bool>((ref) => true);

/// The application id (`com.suskiierrands.app`, `.dev` on the dev flavor),
/// for store links. The default is for tests; `main()` overrides it.
final appPackageNameProvider = Provider<String>(
  (ref) => 'com.suskiierrands.app',
);

/// The Supabase gateway, or null when the flavor has no project credentials
/// (the default until a project is provisioned) — the app then runs on mocks.
/// `Supabase.instance` is initialized in `main.dart` under the same condition,
/// so it is safe to reach here only when configured.
final supabaseGatewayProvider = Provider<SupabaseGateway?>((ref) {
  final config = ref.watch(appConfigProvider);
  if (config.supabaseUrl.isEmpty || config.supabaseAnonKey.isEmpty) {
    return null;
  }
  return SupabaseGateway(Supabase.instance.client);
});

final mockBehaviorProvider = Provider<MockBehavior>((ref) => MockBehavior());

/// The demo world of a build without a backend (no SUPABASE dart-defines).
/// Meet v5 is on in it, and the demo user (Ada) is an eligible tester with
/// a profile, so "Suskii Meet" on the home lands on the swipe deck, and
/// the VIP page is on, against the fake store. A release build always has a
/// backend and never reads this; tests pass their own database.
final mockDatabaseProvider = Provider<MockDatabase>(
  (ref) => MockDatabase()
    ..meet.v5 = true
    ..meet.features.add(MeetFeature.vip),
);

final bootstrapRepositoryProvider = Provider<BootstrapRepository>((ref) {
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseBootstrapRepository(gateway);
  return MockBootstrapRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseAuthRepository(gateway);
  return MockAuthRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Google/Apple on the device. With the mock backend, a stand-in that needs
/// no provider account.
final socialSignInProvider = Provider<SocialSignIn>((ref) {
  if (ref.watch(supabaseGatewayProvider) == null)
    return const MockSocialSignIn();
  return NativeSocialSignIn(ref.watch(appConfigProvider));
});

final userRepositoryProvider = Provider<UserRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseUserRepository(gateway);
  return MockUserRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final requestRepositoryProvider = Provider<RequestRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseRequestRepository(gateway);
  return MockRequestRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final offerRepositoryProvider = Provider<OfferRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseOfferRepository(gateway);
  return MockOfferRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final providerRepositoryProvider = Provider<ProviderRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseProviderRepository(gateway);
  return MockProviderRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final jobProgressRepositoryProvider = Provider<JobProgressRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseJobProgressRepository(gateway);
  return MockJobProgressRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final trackingRepositoryProvider = Provider<TrackingRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseTrackingRepository(gateway);
  return MockTrackingRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseChatRepository(gateway);
  return MockChatRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final walletRepositoryProvider = Provider<WalletRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseWalletRepository(gateway);
  return MockWalletRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final referralRepositoryProvider = Provider<ReferralRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) {
    return SupabaseReferralRepository(
      gateway,
      siteOrigin: ref.watch(appConfigProvider).publicSiteOrigin,
    );
  }
  return MockReferralRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final payoutAccountRepositoryProvider = Provider<PayoutAccountRepository>((
  ref,
) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabasePayoutAccountRepository(gateway);
  return MockPayoutAccountRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// The signed-in person's live payout accounts, default first.
final payoutAccountsProvider = FutureProvider<List<PayoutAccount>>(
  (ref) => ref.watch(payoutAccountRepositoryProvider).getMyAccounts(),
);

/// The banks and mobile money operators a country pays out to.
final payoutInstitutionsProvider =
    FutureProvider.family<List<PayoutInstitution>, String>(
      (ref, countryCode) => ref
          .watch(payoutAccountRepositoryProvider)
          .getInstitutions(countryCode),
    );

final placesRepositoryProvider = Provider<PlacesRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabasePlacesRepository(gateway);
  return MockPlacesRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// The signed-in customer's home address, or null. Refreshed after a save.
final homePlaceProvider = FutureProvider<HomePlace?>((ref) {
  ref.watch(sessionUserIdProvider);
  return ref.watch(placesRepositoryProvider).getHomePlace();
});

/// The account's own phone number as the server shows it, masked, or null
/// when none is on file (OD-79). Refreshed after a save.
final contactPhoneProvider = FutureProvider<ContactPhone?>((ref) {
  ref.watch(sessionUserIdProvider);
  return ref.watch(userRepositoryProvider).myContactPhone();
});

final conciergeRepositoryProvider = Provider<ConciergeRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseConciergeRepository(gateway);
  return MockConciergeRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final paymentRepositoryProvider = Provider<PaymentRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabasePaymentRepository(gateway);
  return MockPaymentRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Goods money on errands with an item float: the receipt, its approval
/// and a top-up (OD-04).
final itemFloatRepositoryProvider = Provider<ItemFloatRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseItemFloatRepository(gateway);
  return MockItemFloatRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final ratingRepositoryProvider = Provider<RatingRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseRatingRepository(gateway);
  return MockRatingRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final safetyRepositoryProvider = Provider<SafetyRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseSafetyRepository(gateway);
  return MockSafetyRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Uploads into the private buckets (proofs, receipts, KYC documents).
final mediaUploadRepositoryProvider = Provider<MediaUploadRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMediaUploadRepository(gateway);
  return MockMediaUploadRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Masked calls: LiveKit through the `call-token` function on the real
/// backend, the mock otherwise.
final callAdapterProvider = Provider<CallAdapter>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return LiveKitCallAdapter.overGateway(gateway);
  return MockCallAdapter(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final catalogRepositoryProvider = Provider<CatalogRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseCatalogRepository(gateway);
  return MockCatalogRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Checks a face with the camera. No company does that for Suskii yet, so with
/// a server there is none: the mock says yes to anybody, and a pretended
/// check is worse than one that says it is not there.
final identityVerificationAdapterProvider =
    Provider<IdentityVerificationAdapter?>((ref) {
      ref.watch(sessionUserIdProvider);
      if (ref.watch(supabaseGatewayProvider) != null) return null;
      return MockIdentityVerificationAdapter(
        ref.watch(mockDatabaseProvider),
        ref.watch(mockBehaviorProvider),
      );
    });

final verificationRepositoryProvider = Provider<VerificationRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseVerificationRepository(gateway);
  return MockVerificationRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final providerKycRepositoryProvider = Provider<ProviderKycRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseProviderKycRepository(gateway);
  return MockProviderKycRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// ---------------------------------------------------------------------------
/// Session / app state
/// ---------------------------------------------------------------------------

final authStateProvider = StreamProvider<AuthState>(
  (ref) => ref.watch(authRepositoryProvider).authStateChanges(),
);

/// The signed-in user's id, or null when signed out. Every data repository
/// watches it, so a change of user rebuilds the whole data graph and the next
/// person on the handset never sees the last one's cached wallet, jobs or
/// tickets (audit 2026-09-27 Y.3).
final sessionUserIdProvider = Provider<String?>(
  (ref) => ref.watch(
    authStateProvider.select((AsyncValue<AuthState> auth) {
      final state = auth.value;
      if (state == null || state.status != AuthStatus.signedIn) return null;
      // Signed in before the profile row is readable: still a session.
      return state.user?.id ?? '';
    }),
  ),
);

/// Refetched when the user changes (a signed-in profile's country wins over
/// the hint server-side) and when the country chosen before sign-in changes.
final bootstrapProvider = FutureProvider<AppBootstrap>((ref) async {
  ref.watch(sessionUserIdProvider);
  final firstLoad = ref.read(_bootstrapLoadedProvider);
  try {
    final boot = await ref
        .watch(bootstrapRepositoryProvider)
        .getBootstrap(countryCode: ref.watch(selectedCountryProvider));
    firstLoad
      ..done = true
      ..clock = (ServerClock()..sync(boot.serverTime));
    return boot;
  } on AppError catch (error) {
    if (firstLoad.done || error.code != ErrorCodes.network) rethrow;
    throw _ColdStartNetworkError(error);
  }
}, retry: _bootstrapRetry);

/// The rule for every provider without one of its own. Riverpod reads a failed
/// provider again, ten times over 38 seconds, and its page shows loading all
/// the while. That suits a connection that dropped or a session being renewed;
/// a refusal is the same answer the tenth time, so the page says it at once.
Duration? appRetry(int retryCount, Object error) =>
    error is AppError &&
        error.code != ErrorCodes.network &&
        error.code != ErrorCodes.unauthenticated
    ? null
    : ProviderContainer.defaultRetry(retryCount, error);

/// Riverpod retries a failed provider up to ten times, and while it waits
/// the provider reads as loading, so the router holds the splash. For a
/// backend that never answers that is eleven bootstrap deadlines, over four
/// minutes, before the startup error appears. So a cold start that fails for
/// want of a backend goes there at once; its Retry button is the retry.
///
/// Only the cold start: a refetch keeps its previous value, the router never
/// leaves the current screen for it, and nothing would offer a Retry, so a
/// refetch after sign-in that hits a blip must still recover on its own.
///
/// A closed country, or "please update", is the server's answer and not a
/// blip: asking again only held the splash for over half a minute.
Duration? _bootstrapRetry(int retryCount, Object error) => switch (error) {
  _ColdStartNetworkError() ||
  AppError(
    code: ErrorCodes.countryDisabled || ErrorCodes.forceUpdateRequired,
  ) => null,
  _ => ProviderContainer.defaultRetry(retryCount, error),
};

/// Whether a bootstrap has ever loaded in this container. The retry policy
/// sees only the error, so the provider marks the cold-start one instead.
final _bootstrapLoadedProvider = Provider<_BootstrapLoaded>(
  (ref) => _BootstrapLoaded(),
);

class _BootstrapLoaded {
  bool done = false;

  /// Set the moment the answer arrives. A page that asks for the time minutes
  /// later must not count those minutes into the offset: every deadline would
  /// show them as time that is left.
  ServerClock clock = ServerClock();
}

/// The same code as the error it wraps, so the startup page localizes it
/// exactly as before.
class _ColdStartNetworkError extends AppError {
  _ColdStartNetworkError(AppError cause)
    : super(cause.code, messageKey: cause.messageKey, details: cause.details);
}

/// Customer/Provider mode. Default Customer; Provider requires verification
/// (enforced server-side later, enforced by the repository contract now).
class ModeController extends Notifier<UserMode> {
  bool _seeded = false;

  @override
  UserMode build() {
    // A new user starts in customer mode and is seeded from their own
    // bootstrap, never from the previous user's (audit Y.3).
    ref.watch(sessionUserIdProvider);
    _seeded = false;
    return UserMode.customer;
  }

  void seed(UserMode mode) {
    if (_seeded) return;
    _seeded = true;
    state = mode;
  }

  /// Throws AppError (e.g. ERR_PROVIDER_NOT_VERIFIED) — callers localize.
  Future<void> switchMode(UserMode target) async {
    final mode = await ref
        .read(userRepositoryProvider)
        .setActiveMode(target, idempotencyKey: newIdempotencyKey());
    state = mode;
  }
}

final modeControllerProvider = NotifierProvider<ModeController, UserMode>(
  ModeController.new,
);

/// Mock-driven connectivity. Toggling also flips the mock layer's offline
/// switch so every screen's offline state is demoable.
class ConnectivityController extends Notifier<ConnectivityStatus> {
  @override
  ConnectivityStatus build() => ConnectivityStatus.online;

  void toggleSimulatedOffline() {
    state = state == ConnectivityStatus.online
        ? ConnectivityStatus.offline
        : ConnectivityStatus.online;
    ref.read(mockBehaviorProvider).offline =
        state == ConnectivityStatus.offline;
  }
}

final connectivityProvider =
    NotifierProvider<ConnectivityController, ConnectivityStatus>(
      ConnectivityController.new,
    );

/// ---------------------------------------------------------------------------
/// Screen-level data providers (M1 home/shell surfaces)
/// ---------------------------------------------------------------------------

final activeJobsProvider = FutureProvider<List<JobRequest>>(
  (ref) => ref.watch(requestRepositoryProvider).getMyActiveJobs(),
);

final categoriesProvider = FutureProvider<List<ServiceCategory>>(
  (ref) => ref.watch(catalogRepositoryProvider).getCategories(),
);

final providerHomeProvider = FutureProvider<ProviderHomeSummary>(
  (ref) => ref.watch(providerRepositoryProvider).getHomeSummary(),
);

final nearbyRequestsProvider = StreamProvider<List<JobRequest>>(
  (ref) => ref.watch(providerRepositoryProvider).watchNearbyRequests(),
);

/// The signed-in provider's own offers across all requests (M8.6). Read
/// afresh whenever a screen opens it and live while one shows it, so a
/// customer's counter arrives before it lapses; nothing polls otherwise.
final myOffersProvider = StreamProvider.autoDispose<List<Offer>>(
  (ref) => ref.watch(providerRepositoryProvider).watchMyOffers(),
);

/// What those offers are about, by request.
final myOfferRequestsProvider =
    FutureProvider.autoDispose<Map<String, OfferRequest>>((ref) async {
      final rows = await ref
          .watch(providerRepositoryProvider)
          .getMyOfferRequests();
      // A payment moves the errand on and changes nothing about the offer, so
      // while one is waited for this looks again by itself.
      if (ref.mounted && rows.any((r) => r.status.awaitsPayment)) {
        final again = Timer(const Duration(seconds: 15), ref.invalidateSelf);
        ref.onDispose(again.cancel);
      }
      return <String, OfferRequest>{for (final r in rows) r.requestId: r};
    });

/// Active jobs of the signed-in provider (M8.6), from the accepted offer on.
final providerJobsProvider = StreamProvider<List<JobRequest>>(
  (ref) => ref.watch(providerRepositoryProvider).watchMyJobs(),
);

/// Terminal jobs of the signed-in provider, first page (M8.6).
final providerJobsHistoryProvider = FutureProvider<List<JobRequest>>(
  (ref) => ref.watch(providerRepositoryProvider).getMyJobsHistory(),
);

/// Proofs attached to a job (M8.6 job execution).
final jobProofsProvider = FutureProvider.autoDispose
    .family<List<Proof>, String>(
      (ref, jobId) => ref.watch(jobProgressRepositoryProvider).getProofs(jobId),
    );

/// A proof photo's bytes, by storage path. Read through the authenticated
/// object endpoint, so the `job-proofs` policy decides on every fetch and no
/// shareable URL is ever minted (as Meet photos are read). Null on the mock
/// backend, which has no storage. A new session reads afresh.
final proofPhotoProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, path) async {
      ref.watch(sessionUserIdProvider);
      final gateway = ref.watch(supabaseGatewayProvider);
      if (gateway == null) return null;
      return gateway.authenticatedObject('job-proofs', path);
    });

/// A goods receipt photo, read as proof photos are: through the
/// authenticated object endpoint, where the `receipts` policy lets the job's
/// two participants in. Null on the mock backend, which has no storage.
final floatReceiptPhotoProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, path) async {
      ref.watch(sessionUserIdProvider);
      final gateway = ref.watch(supabaseGatewayProvider);
      if (gateway == null) return null;
      return gateway.authenticatedObject('receipts', path);
    });

/// A photo sent in a job's chat, read as proof photos are: through the
/// authenticated object endpoint, where the `chat-media` policy lets the
/// job's two participants in. Null on the mock backend, which has no storage.
final chatPhotoProvider = FutureProvider.autoDispose.family<Uint8List?, String>(
  (ref, path) async {
    ref.watch(sessionUserIdProvider);
    final gateway = ref.watch(supabaseGatewayProvider);
    if (gateway == null) return null;
    return gateway.authenticatedObject('chat-media', path);
  },
);

/// A photo the customer put on their request, read as proof photos are:
/// through the authenticated object endpoint, where the `request-media`
/// policy lets in the customer, the providers the errand is offered to and
/// the one who took it. Null on the mock backend, which has no storage.
final requestPhotoProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, path) async {
      ref.watch(sessionUserIdProvider);
      final gateway = ref.watch(supabaseGatewayProvider);
      if (gateway == null) return null;
      return gateway.authenticatedObject('request-media', path);
    });

final walletSummaryProvider = FutureProvider<WalletSummary>(
  (ref) => ref.watch(walletRepositoryProvider).getSummary(),
);

final walletTransactionsProvider = FutureProvider<List<WalletTransaction>>(
  (ref) => ref.watch(walletRepositoryProvider).getTransactions(),
);

final voiceConciergeAdapterProvider = Provider<VoiceConciergeAdapter>((ref) {
  ref.watch(sessionUserIdProvider);
  return MockVoiceConciergeAdapter(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Server-time clock, synced when the bootstrap arrived. Every countdown
/// (offer TTL, request expiry) renders against this, never raw device time.
final serverClockProvider = Provider<ServerClock>((ref) {
  ref.watch(bootstrapProvider);
  return ref.read(_bootstrapLoadedProvider).clock;
});

/// ---------------------------------------------------------------------------
/// Screen-level data providers (M3: requests, concierge, offers)
/// ---------------------------------------------------------------------------

final requestDetailProvider = StreamProvider.family<JobRequest, String>(
  (ref, jobId) => ref.watch(requestRepositoryProvider).watchJob(jobId),
);

final offersProvider = StreamProvider.family<List<Offer>, String>(
  (ref, requestId) => ref.watch(offerRepositoryProvider).watchOffers(requestId),
);

/// Server-ranked live offers for the board (`rank_offers`). Rows are in
/// server score order — displayed as-is, never re-sorted client-side (it is
/// not a price sort). It ranks the offers there are when it is asked, so it
/// is asked again whenever one comes, is answered or lapses.
final rankedOffersProvider = FutureProvider.autoDispose
    .family<List<RankedOffer>, String>((ref, requestId) async {
      final repository = ref.watch(offerRepositoryProvider);
      await ref.watch(
        offersProvider(requestId).selectAsync(
          (offers) =>
              <String>[for (final o in offers) '${o.id} ${o.status.name}']
                  .join(','),
        ),
      );
      return repository.getRankedOffers(requestId);
    });

/// Advisory price band per category — a hint next to the preferred-price
/// field, never used to set a price. Keyed by (category, urgency); a null
/// band means the server has no basis at all — show no hint.
final priceBandProvider = FutureProvider.family<PriceBand?, (String, Urgency)>((
  ref,
  key,
) {
  return ref
      .watch(catalogRepositoryProvider)
      .getPriceBand(categoryId: key.$1, urgency: key.$2);
});

/// ---------------------------------------------------------------------------
/// Screen-level data providers (M4: payments, tracking, chat, safety, ratings)
/// ---------------------------------------------------------------------------

final paymentForJobProvider = StreamProvider.family<Payment?, String>(
  (ref, jobId) =>
      ref.watch(paymentRepositoryProvider).watchPaymentForJob(jobId),
);

/// A job's goods money: the float, the provider's receipt and any top-up.
/// Null when the job has no item float.
final itemFloatProvider = StreamProvider.autoDispose.family<ItemFloat?, String>(
  (ref, jobId) => ref.watch(itemFloatRepositoryProvider).watchItemFloat(jobId),
);

/// What the customer will pay for a job, line by line (ADR-0040), with the
/// promo code applied, if any. The server's figures, never worked out here.
final paymentQuoteProvider = FutureProvider.autoDispose
    .family<PaymentQuote, ({String jobId, String? promoCode})>(
      (ref, key) => ref
          .watch(paymentRepositoryProvider)
          .getPaymentQuote(jobId: key.jobId, promoCode: key.promoCode),
    );

/// The provider's side of a job's money: the price, the commission and what
/// they receive. Null for anybody else, the customer included.
final jobEarningsProvider = FutureProvider.autoDispose
    .family<PriceBreakdown?, String>(
      (ref, jobId) =>
          ref.watch(jobProgressRepositoryProvider).getJobEarnings(jobId),
    );

// autoDispose: an open chat polls and holds a realtime topic, so it stops
// when the chat closes instead of running for the rest of the session.
final chatMessagesProvider = StreamProvider.autoDispose
    .family<List<ChatMessage>, String>(
      (ref, jobId) => ref.watch(chatRepositoryProvider).watchMessages(jobId),
    );

// autoDispose: it holds the job's channel and asks the server while a page
// shows it, and not for the rest of the session.
final providerLocationProvider = StreamProvider.autoDispose
    .family<LivePosition, String>(
      (ref, jobId) =>
          ref.watch(trackingRepositoryProvider).watchProviderLocation(jobId),
    );

final activeSosProvider = StreamProvider.family<SosAlert?, String>(
  (ref, jobId) => ref.watch(safetyRepositoryProvider).watchActiveSos(jobId),
);

/// Whether the signed-in person has blocked somebody. Only their own block:
/// that somebody blocked them is not told, and shows as a refused message.
final hasBlockedProvider = FutureProvider.autoDispose.family<bool, String>(
  (ref, userId) => ref.watch(safetyRepositoryProvider).hasBlocked(userId),
);

/// The business a request was placed for (null for a personal request).
final requestBusinessDetailsProvider =
    FutureProvider.family<RequestBusinessDetails?, String>(
      (ref, jobId) =>
          ref.watch(requestRepositoryProvider).getRequestBusinessDetails(jobId),
    );

final myRatingProvider = FutureProvider.family<Rating?, String>(
  (ref, jobId) => ref.watch(ratingRepositoryProvider).getMyRatingForJob(jobId),
);

/// ---------------------------------------------------------------------------
/// M5: disputes, support, promos, settings
/// ---------------------------------------------------------------------------

final disputeRepositoryProvider = Provider<DisputeRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseDisputeRepository(gateway);
  return MockDisputeRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final supportRepositoryProvider = Provider<SupportRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseSupportRepository(gateway);
  return MockSupportRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final promoRepositoryProvider = Provider<PromoRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  if (ref.watch(supabaseGatewayProvider) != null) {
    return const SupabasePromoRepository();
  }
  return MockPromoRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseSettingsRepository(gateway);
  return MockSettingsRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final myDisputesProvider = FutureProvider<List<Dispute>>(
  (ref) => ref.watch(disputeRepositoryProvider).getMyDisputes(),
);

final disputeForJobProvider = StreamProvider.family<Dispute?, String>(
  (ref, jobId) => ref.watch(disputeRepositoryProvider).watchDispute(jobId),
);

/// One dispute as its participant sees it. The page invalidates it after
/// each thing it files, so what it shows is always the server's answer.
final disputeDetailProvider = FutureProvider.autoDispose
    .family<Dispute, String>(
      (ref, disputeId) =>
          ref.watch(disputeRepositoryProvider).getDispute(disputeId),
    );

/// A photo this person filed as dispute evidence, downloaded with their
/// session (the bucket is private, and each side reads only its own folder).
/// Null on the mock, which has no objects to show.
final disputeEvidencePhotoProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, path) async {
      ref.watch(sessionUserIdProvider);
      final gateway = ref.watch(supabaseGatewayProvider);
      if (gateway == null) return null;
      return gateway.authenticatedObject(
        SupabaseDisputeRepository.evidenceBucket,
        path,
      );
    });

final supportTicketsProvider = StreamProvider<List<SupportTicket>>(
  (ref) => ref.watch(supportRepositoryProvider).watchTickets(),
);

final promosProvider = FutureProvider<List<Promo>>(
  (ref) => ref.watch(promoRepositoryProvider).getPromos(),
);

final referralSummaryProvider = FutureProvider<ReferralSummary>(
  (ref) => ref.watch(referralRepositoryProvider).getSummary(),
);

final notificationPrefsProvider = FutureProvider<NotificationPreferences>(
  (ref) => ref.watch(settingsRepositoryProvider).getNotificationPreferences(),
);

final trustedContactsProvider = FutureProvider<List<TrustedContact>>(
  (ref) => ref.watch(settingsRepositoryProvider).getTrustedContacts(),
);

/// ---------------------------------------------------------------------------
/// M6: provider tools + business console
/// ---------------------------------------------------------------------------

final providerToolsRepositoryProvider = Provider<ProviderToolsRepository>((
  ref,
) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseProviderToolsRepository(gateway);
  return MockProviderToolsRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final organizationRepositoryProvider = Provider<OrganizationRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseOrganizationRepository(gateway);
  return MockOrganizationRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

final earningsGoalProvider = FutureProvider<EarningsGoal?>(
  (ref) => ref.watch(providerToolsRepositoryProvider).getEarningsGoal(),
);

final demandHeatmapProvider = FutureProvider<List<DemandZone>>(
  (ref) => ref.watch(providerToolsRepositoryProvider).getDemandHeatmap(),
);

final providerInsightsProvider = FutureProvider<ProviderInsights>(
  (ref) => ref.watch(providerToolsRepositoryProvider).getInsights(),
);

/// The business console's own reads are not kept between visits: a job
/// waiting to be handed out, or a member who has just joined, has to be there
/// the next time the page is opened.
final myOrganizationProvider = FutureProvider.autoDispose<Organization?>(
  (ref) => ref.watch(organizationRepositoryProvider).getMyOrganization(),
);

/// Businesses the user owns or dispatches for (`my_business_accounts`).
final myBusinessAccountsProvider = FutureProvider<List<BusinessAccount>>(
  (ref) => ref.watch(organizationRepositoryProvider).getMyBusinessAccounts(),
);

final myOrgInvitationsProvider =
    FutureProvider.autoDispose<List<OrgInvitation>>(
      (ref) => ref.watch(organizationRepositoryProvider).getMyInvitations(),
    );

final orgMembersProvider = FutureProvider.autoDispose<List<OrgMember>>(
  (ref) => ref.watch(organizationRepositoryProvider).getMembers(),
);

final orgVehiclesProvider = FutureProvider.autoDispose<List<Vehicle>>(
  (ref) => ref.watch(organizationRepositoryProvider).getVehicles(),
);

final orgAssignableJobsProvider = FutureProvider.autoDispose<List<JobRequest>>(
  (ref) => ref.watch(organizationRepositoryProvider).getAssignableJobs(),
);

/// ---------------------------------------------------------------------------
/// Suskii Meet
/// ---------------------------------------------------------------------------

final meetupRepositoryProvider = Provider<MeetupRepository>((ref) {
  ref.watch(sessionUserIdProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (gateway != null) return SupabaseMeetupRepository(gateway);
  return MockMeetupRepository(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  );
});

/// Upcoming meet-ups, optionally near where the person is. The position is
/// sent to sort and filter, and never stored.
final nearbyMeetupsProvider = FutureProvider.autoDispose
    .family<List<Meetup>, GeoPoint?>(
      (ref, near) =>
          ref.watch(meetupRepositoryProvider).listMeetups(near: near),
    );

final myMeetupsProvider = FutureProvider.autoDispose<List<Meetup>>(
  (ref) => ref.watch(meetupRepositoryProvider).myMeetups(),
);

final meetupProvider = FutureProvider.autoDispose.family<Meetup, String>(
  (ref, id) => ref.watch(meetupRepositoryProvider).getMeetup(id),
);

final meetupAttendeesProvider = FutureProvider.autoDispose
    .family<List<MeetupAttendee>, String>(
      (ref, id) => ref.watch(meetupRepositoryProvider).attendees(id),
    );

/// Providers online near a point, for one service or any (ADR-0022): a count
/// and blurred areas, never a position. Keyed by the rounded point so small
/// map drags do not refetch.
final nearbyProvidersProvider = FutureProvider.autoDispose
    .family<NearbyProviders, (double, double, String?)>(
      (ref, args) => ref
          .watch(catalogRepositoryProvider)
          .getNearbyProviders(
            at: GeoPoint(latitude: args.$1, longitude: args.$2),
            categoryId: args.$3,
          ),
    );
