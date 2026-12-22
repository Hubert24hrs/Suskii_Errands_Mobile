import 'dart:async';

import 'package:flutter/material.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../features/account/deletion_pending_page.dart';
import '../features/auth/auth_page.dart';
import '../features/customer/call_page.dart';
import '../features/customer/chat_page.dart';
import '../features/customer/concierge_page.dart';
import '../features/customer/create_request_page.dart';
import '../features/customer/customer_home_page.dart';
import '../features/customer/customer_shell.dart';
import '../features/customer/disputes_page.dart';
import '../features/customer/messages_page.dart';
import '../features/customer/payment_page.dart';
import '../features/customer/profile_page.dart';
import '../features/customer/promos_page.dart';
import '../features/customer/referrals_page.dart';
import '../features/customer/request_detail_page.dart';
import '../features/customer/requests_page.dart';
import '../features/customer/settings_page.dart';
import '../features/customer/support_page.dart';
import '../features/customer/support_ticket_page.dart';
import '../features/customer/tracking_page.dart';
import '../features/customer/voice_concierge_page.dart';
import '../features/customer/wallet_page.dart';
import '../features/meet/account/account_page.dart';
import '../features/meet/activity/activity_page.dart';
import '../features/meet/chat/meet_chat_page.dart';
import '../features/meet/chats/chats_page.dart';
import '../features/meet/common/meet_common.dart';
import '../features/meet/create_meet_page.dart';
import '../features/meet/discover/discover_page.dart';
import '../features/meet/discover/filters_page.dart';
import '../features/meet/events/events_page.dart';
import '../features/meet/explore/card_stack_page.dart';
import '../features/meet/explore/explore_page.dart';
import '../features/meet/games/game_round_page.dart';
import '../features/meet/gate/meet_gate_page.dart';
import '../features/meet/match/match_page.dart';
import '../features/meet/me/basics_page.dart';
import '../features/meet/me/blocked_page.dart';
import '../features/meet/me/edit_profile_page.dart';
import '../features/meet/me/me_page.dart';
import '../features/meet/me/member_prefs_page.dart';
import '../features/meet/me/notifications_page.dart';
import '../features/meet/me/photos_page.dart';
import '../features/meet/me/privacy_page.dart';
import '../features/meet/me/verify_page.dart';
import '../features/meet/meet_detail_page.dart';
import '../features/meet/nearby/nearby_page.dart';
import '../features/meet/onboarding/meet_onboarding_page.dart';
import '../features/meet/profile/meet_profile_page.dart';
import '../features/meet/requests/requests_page.dart';
import '../features/meet/safety/safety_centre_page.dart';
import '../features/meet/shell/meet_entry_page.dart';
import '../features/meet/shell/meet_shell.dart';
import '../features/meet/statuses/status_composer_page.dart';
import '../features/meet/statuses/status_viewer_page.dart';
import '../features/meet/vip/meet_vip_page.dart';
import '../features/onboarding/address_setup_page.dart';
import '../features/onboarding/contact_phone_page.dart';
import '../features/onboarding/role_selection_page.dart';
import '../features/provider/earnings_page.dart';
import '../features/provider/my_offers_page.dart';
import '../features/provider/organization_page.dart';
import '../features/provider/provider_feed_page.dart';
import '../features/provider/provider_job_execution_page.dart';
import '../features/provider/provider_jobs_page.dart';
import '../features/provider/provider_kyc_page.dart';
import '../features/provider/provider_onboarding_page.dart';
import '../features/provider/provider_shell.dart';
import '../features/provider/provider_tools_page.dart';
import '../features/shared/dispute_detail_page.dart';
import '../features/shared/payout_accounts_page.dart';
import '../features/splash/splash_page.dart';
import '../features/startup/closed_country_page.dart';
import '../features/startup/route_not_found_page.dart';
import '../features/startup/startup_error_page.dart';
import '../features/verification/customer_verification_page.dart';
import 'feature_switches.dart';
import 'in_app_launch.dart';
import 'meet_providers.dart';
import 'providers.dart';
import 'secure_screen.dart';

export 'in_app_launch.dart' show InAppLaunch, InAppNavigation;

/// Leaving a screen that closes itself. Routes are flat, so a screen opened
/// by a deep link or a notification has nothing under it to pop back to.
extension LeaveScreen on BuildContext {
  void leave(String fallback) => canPop() ? pop() : go(fallback);
}

/// Route paths — centralized until typed routes (go_router_builder) land in M2.
abstract final class AppRoutes {
  static const String splash = '/splash';
  static const String startupError = '/startup-error';

  /// The first page where Suskii is not open yet, for somebody signed out.
  static const String closedCountry = '/country-closed';

  /// First run after sign-up: "How would you like to use Suskii Errands?"
  static const String chooseRole = '/role';
  static const String auth = '/auth';

  /// Right after sign in: the home address from the device's position
  /// (2026-12-01). `?next=` holds the screen the question interrupted;
  /// `?from=profile` when opened from the profile.
  static const String setupAddress = '/setup/address';

  /// The account's own phone number for Suskii's safety and support team
  /// (OD-79): asked after the role, of every account without one, and
  /// required. `?next=` holds the screen the question interrupted;
  /// `?from=settings` when the number is changed from Settings.
  static const String setupPhone = '/setup/phone';

  /// Shown after signing back in to an account scheduled for deletion.
  static const String deletionPending = '/account/deletion-pending';

  static const String verifyCustomer = '/verify/customer';

  static const String providerOnboarding = '/provider/onboarding';
  static const String providerKyc = '/provider/kyc';

  static const String customerHome = '/customer/home';
  static const String customerRequests = '/customer/requests';
  static const String customerMessages = '/customer/messages';
  static const String customerProfile = '/customer/profile';

  static const String customerRequestsNew = '/customer/requests/new';
  static const String customerConcierge = '/customer/concierge';
  static const String customerConciergeVoice = '/customer/concierge/voice';
  static const String customerRequestDetail = '/customer/requests/:id';

  // M4: payment, tracking, chat, masked call — all job-scoped.
  static const String customerRequestPay = '/customer/requests/:id/pay';
  static const String customerRequestTrack = '/customer/requests/:id/track';
  static const String customerRequestChat = '/customer/requests/:id/chat';
  static const String customerRequestCall = '/customer/requests/:id/call';

  // M5: wallet, referrals, promos, disputes, support, settings.
  static const String customerWallet = '/customer/wallet';
  static const String customerReferrals = '/customer/referrals';
  static const String customerPromos = '/customer/promos';

  /// Kept for links made before disputes had a page of their own; it
  /// redirects to [disputes].
  static const String customerDisputes = '/customer/disputes';
  static const String customerSupport = '/customer/support';
  static const String customerSupportTicket = '/customer/support/:id';
  static const String customerSettings = '/customer/settings';

  // Suskii Meet: either mode, so not under /customer or /provider. `/meet`
  // decides between today's meet-ups page (Meet v5 off) and the Meet shell.
  static const String meet = '/meet';

  // Meet-ups, now Meet's Events (design §6.2). The 1.4.0 paths `/meet/new`
  // and `/meet/<uuid>` redirect here ([_movedRoute]).
  static const String meetNew = '/meet/events/new';
  static const String meetDetail = '/meet/events/:id';
  static String meetDetailPath(String id) => '/meet/events/$id';

  /// Events (Meet redesign): what is on in the city, then the map.
  static const String meetEvents = '/meet/events';
  static const String meetEventsMap = '/meet/events/map';

  // Meet v5 shell tabs.
  static const String meetDiscover = '/meet/discover';
  static const String meetChats = '/meet/chats';
  static const String meetNearby = '/meet/nearby';
  static const String meetExplore = '/meet/explore';
  static const String meetLikes = '/meet/likes';
  static const String meetMe = '/meet/me';

  // Meet v5 pushed routes (M1).
  static const String meetWelcome = '/meet/welcome';
  static const String meetOnboarding = '/meet/onboarding';
  static const String meetFilters = '/meet/filters';
  static const String meetSafety = '/meet/safety';
  static const String meetProfile = '/meet/profile/:profileId';
  static const String meetMatch = '/meet/matches/:matchId';
  static const String meetChat = '/meet/chats/:conversationId';
  static const String meetStatusNew = '/meet/statuses/new';
  static const String meetStatusView = '/meet/statuses/:profileId';
  static const String meetGame = '/meet/games/:roundId';
  static const String meetMeEdit = '/meet/me/edit';
  static const String meetMePhotos = '/meet/me/photos';
  static const String meetMePrivacy = '/meet/me/privacy';
  static const String meetMeNotifications = '/meet/me/notifications';
  static const String meetMeBlocked = '/meet/me/blocked';
  static const String meetMeVerify = '/meet/me/verify';
  static const String meetMeVip = '/meet/me/vip';
  static const String meetMeSettings = '/meet/me/settings';
  static const String meetMeBasics = '/meet/me/basics';
  static const String meetMePrefs = '/meet/me/prefs';
  static const String meetRequests = '/meet/requests';
  static const String meetStack = '/meet/stack/:tab';
  static String meetStackPath(ExploreTab tab) => '/meet/stack/${tab.wire}';
  static String meetPaywallPath(MeetTier tier) =>
      '/meet/me/vip?tab=${tier.wire}';

  static String meetProfilePath(String id) => '/meet/profile/$id';
  static String meetMatchPath(String id) => '/meet/matches/$id';
  static String meetChatPath(String id, {bool game = false}) =>
      game ? '/meet/chats/$id?game=1' : '/meet/chats/$id';
  static String meetStatusPath(String profileId) => '/meet/statuses/$profileId';
  static String meetGamePath(String roundId) => '/meet/games/$roundId';

  static String customerSupportTicketPath(String id) => '/customer/support/$id';

  static String customerRequestDetailPath(String id) =>
      '/customer/requests/$id';
  static String customerRequestPayPath(String id) =>
      '/customer/requests/$id/pay';
  static String customerRequestTrackPath(String id) =>
      '/customer/requests/$id/track';
  static String customerRequestChatPath(String id) =>
      '/customer/requests/$id/chat';
  static String customerRequestCallPath(String id) =>
      '/customer/requests/$id/call';

  static const String providerFeed = '/provider/feed';
  static const String providerJobs = '/provider/jobs';
  static const String providerEarnings = '/provider/earnings';
  static const String providerProfile = '/provider/profile';

  /// Either mode: providers are paid earnings, and anybody can withdraw
  /// referral money. Also the server's notification link for the account
  /// checks, so a push lands here as is.
  static const String payoutAccounts = '/earnings/payout-accounts';

  // Disputes, from either side of a job, so not under /customer or /provider:
  // the customer opens one, the provider answers it, and the same
  // notification link (`/disputes/<id>`) reaches both.
  static const String disputes = '/disputes';
  static const String disputeDetail = '/disputes/:id';
  static String disputeDetailPath(String id) => '/disputes/$id';

  static const String providerTools = '/provider/tools';
  static const String providerOrg = '/provider/org';

  // M8.6: provider offers + job execution — job-scoped like the M4 routes.
  static const String providerOffers = '/provider/offers';
  static const String providerJobExecution = '/provider/jobs/:id';
  static const String providerJobChat = '/provider/jobs/:id/chat';
  static const String providerJobCall = '/provider/jobs/:id/call';

  static String providerJobExecutionPath(String id) => '/provider/jobs/$id';
  static String providerJobChatPath(String id) => '/provider/jobs/$id/chat';
  static String providerJobCallPath(String id) => '/provider/jobs/$id/call';
}

/// Simple boolean flag controller (Riverpod 3 has no legacy StateProvider).
class BoolFlag extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

/// One about the person signed in: a new session starts without it.
class SessionFlag extends BoolFlag {
  @override
  bool build() {
    ref.watch(sessionUserIdProvider);
    return super.build();
  }
}

/// The user chose to let a scheduled deletion proceed for this session, so
/// the deletion-pending screen is not shown again until the next sign-in.
final deletionPromptDismissedProvider = NotifierProvider<SessionFlag, bool>(
  SessionFlag.new,
);

/// A reset code has been sent for checking and the new password is not saved
/// yet. The code signs the person in, and without this the redirect would
/// leave the sign in page before the password is set, so a failure to save it
/// would have nowhere to show. Only the sign in page sets and clears it.
final passwordRecoveryProvider = NotifierProvider<BoolFlag, bool>(BoolFlag.new);

/// The role screen was answered in this session. The profile the router
/// reads still says otherwise until it is fetched again, and without this the
/// redirect would send the person straight back. A new session starts unset.
class RoleAnswered extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(sessionUserIdProvider);
    return false;
  }

  void set(bool value) => state = value;
}

final roleAnsweredProvider = NotifierProvider<RoleAnswered, bool>(
  RoleAnswered.new,
);

/// The phone number was saved in this session. As with [RoleAnswered], the
/// signed-in user the router reads may still say there is none until it is
/// fetched again; a new session starts unset.
class ContactPhoneAnswered extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(sessionUserIdProvider);
    return false;
  }

  void set(bool value) => state = value;
}

final contactPhoneAnsweredProvider =
    NotifierProvider<ContactPhoneAnswered, bool>(ContactPhoneAnswered.new);

/// Screens a signed-in person only passes through: once the questions are
/// answered, the router sends them home from any of these.
const Set<String> _passThroughRoutes = <String>{
  AppRoutes.splash,
  AppRoutes.startupError,
  AppRoutes.closedCountry,
  AppRoutes.auth,
  AppRoutes.chooseRole,
  AppRoutes.deletionPending,
};

/// The questions that hold the screen they interrupted in `next`.
const Set<String> _questionRoutes = <String>{
  AppRoutes.setupPhone,
  AppRoutes.setupAddress,
};

/// [question] for somebody on [location], holding the screen to go on to
/// afterwards: this one, the one an earlier question was holding, or none
/// when it is one the router would only send home from.
@visibleForTesting
String questionRedirect(String question, Uri location) {
  final next = _questionRoutes.contains(location.path)
      ? questionNext(location.queryParameters['next'])
      : _passThroughRoutes.contains(location.path)
      ? null
      : location.toString();
  if (next == null) return question;
  return Uri(
    path: question,
    queryParameters: <String, String>{'next': next},
  ).toString();
}

/// [next] when it names a screen of this app other than one of the questions,
/// else null.
@visibleForTesting
String? questionNext(String? next) {
  final target = next == null ? null : Uri.tryParse(next);
  if (target == null ||
      target.hasScheme ||
      target.hasAuthority ||
      !target.path.startsWith('/') ||
      _questionRoutes.contains(target.path)) {
    return null;
  }
  return target.toString();
}

/// Goes on once one of the questions after sign in is answered: to `next`, or
/// home when there is none. A question still to come takes over and holds
/// `next` in turn. A page without tabs opens over home, because opened alone
/// it would have no way back (M4), and one of Meet's over Meet's own home.
///
/// A provider, so it can be taken before an answer is sent: the router may
/// have left the page by the time the answer is saved. A tapped notification
/// is followed the same way, for the same reason.
final goOnProvider = Provider<void Function(String? next, {Object? extra})>((
  ref,
) {
  return (String? next, {Object? extra}) {
    final home = ref.read(modeControllerProvider) == UserMode.provider
        ? AppRoutes.providerFeed
        : AppRoutes.customerHome;
    // The redirect is synchronous, so where `next` leads is known at once and
    // only the last of these is ever built.
    final router = ref.read(routerProvider)..go(next ?? home, extra: extra);
    if (next == null || !_needsHomeBeneath(router)) return;
    // The redirect moves people on by the page beneath, and somebody whose
    // Meet is closed or whose profile there is gone must leave its pages.
    final overMeet =
        _basePath(router).startsWith('${AppRoutes.meet}/') &&
        meetRedirect(
              AppRoutes.meetDiscover,
              ref.read(meetAccessProvider).value,
            ) ==
            null;
    router.go(overMeet ? AppRoutes.meetDiscover : home);
    if (_questionRoutes.contains(_basePath(router))) {
      // Provider set up opens before the address is asked for; home does not.
      router.go(next, extra: extra);
    } else {
      unawaited(router.push(next, extra: extra));
    }
  };
});

/// The page [router] is on, or the one beneath those opened over it.
String _basePath(GoRouter router) =>
    router.routerDelegate.currentConfiguration.uri.path;

bool _needsHomeBeneath(GoRouter router) {
  final at = router.routerDelegate.currentConfiguration;
  final path = _basePath(router);
  if (at.isError || at.matches.first is ShellRouteMatch) return false;
  if (_questionRoutes.contains(path) || _passThroughRoutes.contains(path)) {
    return false;
  }
  // Meet's gate and its profile form have a close of their own, and the
  // redirect moves people on from the gate, which it does only for the page
  // beneath the others.
  return path != AppRoutes.meetWelcome && path != AppRoutes.meetOnboarding;
}

/// Pages of the account rather than of one side of the marketplace, whatever
/// their path says: the Profile tab opens them in both modes, and support is
/// a provider's only way to cancel a paid job (B3, V1).
bool _isAccountRoute(String loc) => switch (loc) {
  AppRoutes.customerWallet ||
  AppRoutes.customerReferrals ||
  AppRoutes.customerPromos ||
  AppRoutes.customerSupport ||
  AppRoutes.customerSettings => true,
  _ => loc.startsWith('${AppRoutes.customerSupport}/'),
};

/// Triggers redirect re-evaluation when session, bootstrap or mode change.
final _routerRefreshProvider = Provider<ValueNotifier<int>>((ref) {
  final notifier = ValueNotifier<int>(0);
  ref
    ..listen(authStateProvider, (_, _) => notifier.value++)
    ..listen(selectedCountryProvider, (_, _) => notifier.value++)
    ..listen(modeControllerProvider, (_, _) => notifier.value++)
    ..listen(bootstrapProvider, (_, _) => notifier.value++)
    ..listen(deletionPromptDismissedProvider, (_, _) => notifier.value++)
    ..listen(roleAnsweredProvider, (_, _) => notifier.value++)
    ..listen(contactPhoneAnsweredProvider, (_, _) => notifier.value++)
    ..listen(passwordRecoveryProvider, (_, _) => notifier.value++)
    ..listen(addressPromptSeenProvider, (_, _) => notifier.value++);
  ref.onDispose(notifier.dispose);
  return notifier;
});

bool _isKycFlowRoute(String loc) =>
    loc == AppRoutes.providerOnboarding || loc == AppRoutes.providerKyc;

/// Where [path], from a link an older build made, is now; null when it has
/// not moved.
String? _movedRoute(String path) {
  // The intro pages of builds up to 1.6.0 (38). Somebody signed in passes
  // through sign in to their home.
  if (path == '/welcome' || path == '/onboarding') return AppRoutes.auth;
  // The 1.4.0 meet-up paths (old pushes, App Links, bookmarks) now live under
  // Meet's Events.
  if (path == '/meet/new') return AppRoutes.meetNew;
  final meetup = RegExp(r'^/meet/([0-9a-fA-F-]{36})$').firstMatch(path);
  return meetup == null ? null : AppRoutes.meetDetailPath(meetup.group(1)!);
}

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: AppRoutes.splash,
    // watch, not read: nothing else depends on _routerRefreshProvider, and a provider with no
    // dependants keeps its ref.listen subscriptions paused, so authStateProvider was never
    // subscribed and redirect kept seeing signedOut: sign-in never left /auth (M3.15).
    refreshListenable: Listenable.merge(<Listenable>[
      ref.watch(_routerRefreshProvider),
      ref.watch(meetRouterRefreshProvider),
    ]),
    // A deep link to nothing lands on a branded, localized page with a way
    // home, never on go_router's default error screen.
    errorBuilder: (context, state) => const RouteNotFoundPage(),
    redirect: (context, state) {
      // 0. App Links arrive as https://<host>/app/<route> (AndroidManifest,
      // Runner.entitlements). The prefix is what keeps the website's own
      // pages from being claimed by the app; the rest is a route here, and
      // the gates below still apply to it.
      final path = state.uri.path;
      final isAppLink = path == '/app' || path.startsWith('/app/');
      final route = isAppLink ? path.substring('/app'.length) : path;
      // 0b. Resolved in the same step: a redirect to an address without a
      // route is "not found" at once, without coming back here.
      final moved = _movedRoute(route);
      if (isAppLink || moved != null) {
        return Uri(
          path:
              moved ??
              (route.isEmpty || route == '/' ? AppRoutes.customerHome : route),
          query: state.uri.query.isEmpty ? null : state.uri.query,
        ).toString();
      }

      final loc = state.matchedLocation;
      final boot = ref.read(bootstrapProvider);

      // 1. First bootstrap still loading → splash. A refetch (new user, new
      // country) keeps its previous value and does not flash the splash.
      // Splash holds while loading: letting it fall through to the auth
      // gate sent it to /auth, which sent it back here — a redirect loop
      // that flashed go_router's error screen on every cold start.
      if (!boot.hasValue && boot.isLoading) {
        return loc == AppRoutes.splash ? null : AppRoutes.splash;
      }

      // 2. Bootstrap failed (e.g. country disabled, offline) → startup error.
      if (!boot.hasValue && boot.hasError) {
        return loc == AppRoutes.startupError ? null : AppRoutes.startupError;
      }

      // 3. Auth gate. Signed out is the sign in page, the first time too
      // (owner, 2026-12-22). Only one page comes before it: the one that says
      // Suskii is not open where this phone is. Its button chooses the open
      // country, which ends it. Not while the session is still being read,
      // and nobody already on the sign in page is taken away from it.
      final auth = ref.read(authStateProvider).value;
      final signedIn = auth?.status == AuthStatus.signedIn;
      if (!signedIn) {
        final closed = boot.value?.closedCountry;
        final sayClosed =
            closed != null &&
            closed == ref.read(selectedCountryProvider)?.toUpperCase() &&
            auth != null &&
            loc != AppRoutes.auth;
        final first = sayClosed ? AppRoutes.closedCountry : AppRoutes.auth;
        return loc == first ? null : first;
      }

      // 3b. Signed in by a reset code, new password not saved yet: stay on
      // the page that can say whether it was.
      if (ref.read(passwordRecoveryProvider)) {
        return loc == AppRoutes.auth ? null : AppRoutes.auth;
      }

      // 4. An account scheduled for deletion: offer to keep it before
      // anything else, once per session.
      final deletionDue =
          boot.value?.accountDeletionScheduledFor != null &&
          !ref.read(deletionPromptDismissedProvider);
      if (deletionDue) {
        return loc == AppRoutes.deletionPending
            ? null
            : AppRoutes.deletionPending;
      }
      // 4b. First run: how this account will use the app, asked once. Every
      // account that existed before the question counts as having answered.
      final me = auth?.user ?? boot.value?.user;
      if (me != null && !me.roleSelected && !ref.read(roleAnsweredProvider)) {
        return loc == AppRoutes.chooseRole ? null : AppRoutes.chooseRole;
      }
      // 4c. Then the account's own phone number (OD-79), in either mode and
      // on every screen: it is required, so only signing out goes past it.
      // The screen it interrupted waits in `next`, which is how a provider
      // who has just chosen that role still reaches provider onboarding.
      if (me != null &&
          !me.hasContactPhone &&
          !ref.read(contactPhoneAnsweredProvider)) {
        return loc == AppRoutes.setupPhone
            ? null
            : questionRedirect(AppRoutes.setupPhone, state.uri);
      }
      // 4d. Then the home address, asked once on this device, in customer
      // mode, holding the same `next`. A provider finishing onboarding is not
      // interrupted; they see it when they arrive home.
      if (!ref.read(addressPromptSeenProvider) &&
          ref.read(modeControllerProvider) == UserMode.customer &&
          !_isKycFlowRoute(loc)) {
        return loc == AppRoutes.setupAddress
            ? null
            : questionRedirect(AppRoutes.setupAddress, state.uri);
      }
      // Not the phone number or the address page: once answered, both stay
      // open as places to change the answer from.
      if (_passThroughRoutes.contains(loc)) {
        return ref.read(modeControllerProvider) == UserMode.provider
            ? AppRoutes.providerFeed
            : AppRoutes.customerHome;
      }

      // The old disputes list, from links made before it belonged to both
      // modes; ahead of the guard, which would send a provider to the feed.
      if (loc == AppRoutes.customerDisputes) return AppRoutes.disputes;

      // 5. Mode guard: each mode owns its shell. KYC/onboarding routes stay
      // reachable from customer mode — that is where provider verification
      // starts. Unverified provider-mode attempts open provider onboarding.
      // Somebody already in provider mode was verified once: an ID that ran
      // out, or a newer one refused, must not lock them out of a job they are
      // paid for, their earnings and the way back to customer mode. The
      // server gives them no new work.
      final mode = ref.read(modeControllerProvider);
      if (loc.startsWith('/provider')) {
        if (_isKycFlowRoute(loc)) return null;
        final user = auth?.user ?? boot.value?.user;
        final verified =
            user?.providerVerification == VerificationStatus.verified;
        if (!verified && mode != UserMode.provider) {
          return AppRoutes.providerOnboarding;
        }
        if (mode != UserMode.provider) return AppRoutes.customerHome;
      }
      if (loc.startsWith('/customer') &&
          mode == UserMode.provider &&
          !_isAccountRoute(loc)) {
        return AppRoutes.providerFeed;
      }

      // 6. Suskii Meet: either mode.
      if (loc == AppRoutes.meet || loc.startsWith('/meet/')) {
        return meetRedirect(
          loc,
          ref.read(meetAccessProvider).value,
          location: state.uri.toString(),
          from: state.uri.queryParameters['from'],
        );
      }
      return null;
    },
    routes: <RouteBase>[
      GoRoute(
        path: AppRoutes.splash,
        builder: (context, state) => const SplashPage(),
      ),
      GoRoute(
        path: AppRoutes.startupError,
        builder: (context, state) => const StartupErrorPage(),
      ),
      GoRoute(
        path: AppRoutes.closedCountry,
        builder: (context, state) => const ClosedCountryPage(),
      ),
      GoRoute(
        path: AppRoutes.chooseRole,
        builder: (context, state) => const RoleSelectionPage(),
      ),
      GoRoute(
        path: AppRoutes.setupAddress,
        builder: (context, state) => AddressSetupPage(
          fromProfile: state.uri.queryParameters['from'] == 'profile',
          next: questionNext(state.uri.queryParameters['next']),
        ),
      ),
      GoRoute(
        path: AppRoutes.setupPhone,
        builder: (context, state) => ContactPhonePage(
          fromSettings: state.uri.queryParameters['from'] == 'settings',
          next: questionNext(state.uri.queryParameters['next']),
        ),
      ),
      GoRoute(
        path: AppRoutes.auth,
        builder: (context, state) => const AuthPage(),
      ),
      GoRoute(
        path: AppRoutes.deletionPending,
        builder: (context, state) => const DeletionPendingPage(),
      ),
      GoRoute(
        path: AppRoutes.verifyCustomer,
        builder: (context, state) =>
            const SecureScreen(child: CustomerVerificationPage()),
      ),
      GoRoute(
        path: AppRoutes.providerOnboarding,
        builder: (context, state) => const ProviderOnboardingPage(),
      ),
      GoRoute(
        path: AppRoutes.providerKyc,
        builder: (context, state) => SecureScreen(
          child: ProviderKycPage(
            firstRun: state.uri.queryParameters['firstRun'] == '1',
          ),
        ),
      ),
      // M3: create-request, concierge and request detail. Declared before the
      // shells so `/customer/requests/new` wins over `/customer/requests/:id`.
      GoRoute(
        path: AppRoutes.customerRequestsNew,
        builder: (context, state) {
          final q = state.uri.queryParameters;
          return CreateRequestPage(
            prefill: q.isEmpty
                ? null
                : CreateRequestPrefill(
                    categoryId: q['categoryId'],
                    customCategoryLabel: q['customLabel'],
                    description: q['description'],
                    pickupLabel: q['pickup'],
                    pickupLandmark: q['landmark'],
                    destinationLabel: q['destination'],
                    urgency: Urgency.values
                        .where((u) => u.name == q['urgency'])
                        .firstOrNull,
                    scheduledAt: DateTime.tryParse(q['scheduledAt'] ?? ''),
                    // A link never sets the currency: the form prices in
                    // the country's own.
                    preferredPriceMinor: int.tryParse(q['priceMinor'] ?? ''),
                  ),
          );
        },
      ),
      // Ask Suskii is behind a switch (feature_switches.dart). While it is
      // off nothing offers it, and a link here opens the home page instead of
      // a conversation the server would refuse.
      GoRoute(
        path: AppRoutes.customerConcierge,
        redirect: (context, state) =>
            (ref.read(bootstrapProvider).value?.askSuskiiOn ?? false)
            ? null
            : AppRoutes.customerHome,
        builder: (context, state) => const ConciergePage(),
      ),
      GoRoute(
        path: AppRoutes.customerConciergeVoice,
        // The voice session is the mock adapter's demo. On a real backend
        // nothing offers it, and a link straight here goes to the text
        // concierge instead of a pretend call.
        redirect: (context, state) =>
            ref.read(appConfigProvider).usesMockBackend &&
                (ref.read(bootstrapProvider).value?.askSuskiiOn ?? false)
            ? null
            : AppRoutes.customerConcierge,
        builder: (context, state) => VoiceConciergePage(
          conversationId: state.uri.queryParameters['conversationId'] ?? '',
        ),
      ),
      GoRoute(
        path: AppRoutes.customerRequestDetail,
        builder: (context, state) =>
            RequestDetailPage(jobId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.customerRequestPay,
        builder: (context, state) => SecureScreen(
          child: PaymentPage(jobId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.customerRequestTrack,
        builder: (context, state) =>
            TrackingPage(jobId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.customerRequestChat,
        builder: (context, state) =>
            ChatPage(jobId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.customerRequestCall,
        builder: (context, state) => CallPage(
          jobId: state.pathParameters['id']!,
          autoStart: launchedInApp(state),
        ),
      ),
      GoRoute(
        path: AppRoutes.meet,
        builder: (context, state) =>
            MeetEntryPage(from: state.uri.queryParameters['from']),
      ),
      // `new` before `:id`, or it would be read as an id.
      GoRoute(
        path: AppRoutes.meetNew,
        builder: (context, state) => const CreateMeetPage(),
      ),
      GoRoute(
        path: AppRoutes.meetEvents,
        builder: (context, state) => const MeetFrame(child: MeetEventsPage()),
      ),
      GoRoute(
        path: AppRoutes.meetEventsMap,
        builder: (context, state) =>
            const MeetFrame(child: MeetEventsMapPage()),
      ),
      GoRoute(
        path: AppRoutes.meetDetail,
        builder: (context, state) =>
            MeetDetailPage(meetupId: state.pathParameters['id']!),
      ),
      // Meet v5 pushed routes: static segments before parameters.
      GoRoute(
        path: AppRoutes.meetWelcome,
        builder: (context, state) => const MeetFrame(child: MeetGatePage()),
      ),
      GoRoute(
        path: AppRoutes.meetOnboarding,
        builder: (context, state) =>
            const MeetFrame(child: MeetOnboardingPage()),
      ),
      GoRoute(
        path: AppRoutes.meetFilters,
        builder: (context, state) => const MeetFrame(child: MeetFiltersPage()),
      ),
      GoRoute(
        path: AppRoutes.meetSafety,
        builder: (context, state) => MeetFrame(
          child: MeetSafetyCentrePage(
            suspended: state.uri.queryParameters['suspended'] == '1',
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetProfile,
        builder: (context, state) => MeetFrame(
          secure: true,
          // Opening a profile records a visit its owner can see.
          child: LinkOpenGate(
            open: launchedInApp(state),
            icon: Icons.person_outline,
            label: (l10n) => l10n.meetViewProfile,
            fallback: AppRoutes.meetDiscover,
            child: MeetProfilePage(
              profileId: state.pathParameters['profileId']!,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetMatch,
        builder: (context, state) => MeetFrame(
          secure: true,
          child: MeetMatchPage(matchId: state.pathParameters['matchId']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetChat,
        builder: (context, state) => MeetFrame(
          secure: true,
          child: MeetChatPage(
            conversationId: state.pathParameters['conversationId']!,
            openGames: state.uri.queryParameters['game'] == '1',
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetStatusNew,
        builder: (context, state) =>
            const MeetFrame(immersive: true, child: MeetStatusComposerPage()),
      ),
      GoRoute(
        path: AppRoutes.meetStatusView,
        builder: (context, state) => MeetFrame(
          secure: true,
          immersive: true,
          // Viewing a status tells its owner who saw it.
          child: LinkOpenGate(
            open: launchedInApp(state),
            icon: Icons.amp_stories_outlined,
            label: (l10n) => l10n.meetViewStatus,
            fallback: AppRoutes.meetChats,
            child: MeetStatusViewerPage(
              profileId: state.pathParameters['profileId']!,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetGame,
        builder: (context, state) => MeetFrame(
          secure: true,
          child: MeetGameRoundPage(roundId: state.pathParameters['roundId']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetMeEdit,
        builder: (context, state) =>
            const MeetFrame(child: MeetEditProfilePage()),
      ),
      GoRoute(
        path: AppRoutes.meetMePhotos,
        builder: (context, state) =>
            const MeetFrame(secure: true, child: MeetPhotosPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMePrivacy,
        builder: (context, state) => const MeetFrame(child: MeetPrivacyPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMeNotifications,
        builder: (context, state) =>
            const MeetFrame(child: MeetNotificationsPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMeBlocked,
        builder: (context, state) => const MeetFrame(child: MeetBlockedPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMeVerify,
        builder: (context, state) =>
            const MeetFrame(secure: true, child: MeetVerifyPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMeVip,
        builder: (context, state) => MeetFrame(
          child: MeetVipPage(
            initialTier:
                MeetTier.fromWire(state.uri.queryParameters['tab']) ??
                MeetTier.gold,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.meetMeSettings,
        builder: (context, state) => const MeetFrame(child: MeetMePage()),
      ),
      GoRoute(
        path: AppRoutes.meetMeBasics,
        builder: (context, state) => const MeetFrame(child: MeetBasicsPage()),
      ),
      GoRoute(
        path: AppRoutes.meetMePrefs,
        builder: (context, state) =>
            const MeetFrame(child: MeetMemberPrefsPage()),
      ),
      GoRoute(
        path: AppRoutes.meetRequests,
        builder: (context, state) =>
            const MeetFrame(secure: true, child: MeetRequestsPage()),
      ),
      GoRoute(
        path: AppRoutes.meetStack,
        builder: (context, state) => MeetFrame(
          secure: true,
          child: MeetCardStackPage(
            tab:
                ExploreTab.values
                    .where((t) => t.wire == state.pathParameters['tab'])
                    .firstOrNull ??
                ExploreTab.nearby,
          ),
        ),
      ),
      // The People-by-band page Explore replaced; still reachable.
      GoRoute(
        path: AppRoutes.meetNearby,
        builder: (context, state) =>
            const MeetFrame(secure: true, child: MeetNearbyPage()),
      ),
      // M5 routes — declared before the shells like the M3/M4 routes.
      GoRoute(
        path: AppRoutes.customerWallet,
        builder: (context, state) => const SecureScreen(child: WalletPage()),
      ),
      // Both pages are behind a switch the server turns on
      // (feature_switches.dart). While it is off the profile does not list
      // them, and a link or a notification that points here opens the
      // profile instead.
      GoRoute(
        path: AppRoutes.customerReferrals,
        redirect: (context, state) =>
            (ref.read(bootstrapProvider).value?.referralsOn ?? false)
            ? null
            : AppRoutes.customerProfile,
        builder: (context, state) => const ReferralsPage(),
      ),
      GoRoute(
        path: AppRoutes.customerPromos,
        redirect: (context, state) =>
            (ref.read(bootstrapProvider).value?.promosOn ?? false)
            ? null
            : AppRoutes.customerProfile,
        builder: (context, state) => const PromosPage(),
      ),
      GoRoute(
        path: AppRoutes.customerDisputes,
        redirect: (context, state) => AppRoutes.disputes,
      ),
      GoRoute(
        path: AppRoutes.disputes,
        builder: (context, state) => const DisputesPage(),
      ),
      GoRoute(
        path: AppRoutes.disputeDetail,
        builder: (context, state) =>
            DisputeDetailPage(disputeId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.customerSupport,
        builder: (context, state) => const SupportPage(),
      ),
      GoRoute(
        path: AppRoutes.customerSupportTicket,
        builder: (context, state) =>
            SupportTicketPage(ticketId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.customerSettings,
        builder: (context, state) => const SettingsPage(),
      ),
      GoRoute(
        path: AppRoutes.payoutAccounts,
        builder: (context, state) =>
            const SecureScreen(child: PayoutAccountsPage()),
      ),
      // M6 routes — provider tools + business console.
      GoRoute(
        path: AppRoutes.providerTools,
        builder: (context, state) =>
            const SecureScreen(child: ProviderToolsPage()),
      ),
      GoRoute(
        path: AppRoutes.providerOrg,
        builder: (context, state) => const OrganizationPage(),
      ),
      // M8.6 routes — provider offers, job execution and provider-scoped chat
      // (the customer chat route redirects away in provider mode).
      GoRoute(
        path: AppRoutes.providerOffers,
        builder: (context, state) => const MyOffersPage(),
      ),
      GoRoute(
        path: AppRoutes.providerJobExecution,
        builder: (context, state) =>
            ProviderJobExecutionPage(jobId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.providerJobChat,
        builder: (context, state) =>
            ChatPage(jobId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.providerJobCall,
        builder: (context, state) => CallPage(
          jobId: state.pathParameters['id']!,
          returnPath: AppRoutes.providerJobExecutionPath(
            state.pathParameters['id']!,
          ),
          autoStart: launchedInApp(state),
        ),
      ),
      // Suskii Meet v5: Home, Chats, Explore, Activity, Account.
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            MeetShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.meetDiscover,
                builder: (context, state) =>
                    const SecureScreen(child: DiscoverPage()),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.meetChats,
                builder: (context, state) =>
                    const SecureScreen(child: MeetChatsPage()),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.meetExplore,
                builder: (context, state) =>
                    const SecureScreen(child: MeetExplorePage()),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.meetLikes,
                builder: (context, state) =>
                    const SecureScreen(child: MeetActivityPage()),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.meetMe,
                builder: (context, state) => const MeetAccountPage(),
              ),
            ],
          ),
        ],
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            CustomerShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.customerHome,
                builder: (context, state) => const CustomerHomePage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.customerRequests,
                builder: (context, state) => const CustomerRequestsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.customerMessages,
                builder: (context, state) => const MessagesPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.customerProfile,
                builder: (context, state) => const ProfilePage(),
              ),
            ],
          ),
        ],
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            ProviderShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.providerFeed,
                builder: (context, state) => const ProviderFeedPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.providerJobs,
                builder: (context, state) => const ProviderJobsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.providerEarnings,
                builder: (context, state) =>
                    const SecureScreen(child: EarningsPage()),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.providerProfile,
                builder: (context, state) => const ProfilePage(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});

/// Where Meet sends somebody, from `meet_get_state` (design §6.2): the gate
/// until they are in and on the current guidelines, the safety centre while
/// suspended (also once they have deleted their profile there), onboarding
/// until they have a profile, else Discover.
String meetLanding(MeetState state) {
  final guidelinesOk = !(state.guidelines?.outdated ?? true);
  if (state.eligibility != MeetEligibility.eligible || !guidelinesOk) {
    return AppRoutes.meetWelcome;
  }
  if (state.suspended) return '${AppRoutes.meetSafety}?suspended=1';
  final profile = state.profile;
  if (profile == null ||
      profile.status == MeetProfileStatus.draft ||
      profile.status == MeetProfileStatus.removed) {
    return AppRoutes.meetOnboarding;
  }
  return AppRoutes.meetDiscover;
}

/// The Meet redirect for [loc], given the access state. Meet-ups (Events)
/// stay reachable whatever the state, because they are the 1.4.0 feature.
///
/// While `meet_get_state` has not answered (still loading, or failed) a
/// Meet screen is not built: a cold-start push or App Link to one waits on
/// `/meet` with its address ([location]) in `from`. `/meet` is a spinner
/// while loading and today's meet-ups page on an error or with Meet off,
/// as it is for anybody entering from home; once Meet is confirmed, the
/// router runs this again and goes on to [from], through the same checks.
String? meetRedirect(
  String loc,
  MeetState? access, {
  String? location,
  String? from,
}) {
  if (loc.startsWith('/meet/events')) return null;
  if (access == null) {
    if (loc == AppRoutes.meet) return null;
    return Uri(
      path: AppRoutes.meet,
      queryParameters: <String, String>{'from': location ?? loc},
    ).toString();
  }
  if (!access.v5) return loc == AppRoutes.meet ? null : AppRoutes.meet;
  final landing = meetLanding(access);
  if (loc == AppRoutes.meet) {
    final target = from == null ? null : Uri.tryParse(from);
    if (target != null &&
        !target.hasScheme &&
        !target.hasAuthority &&
        target.path.startsWith('/meet/') &&
        // The safety centre does not wait for anybody to be in. Suspended,
        // it is the landing page already.
        (landing == AppRoutes.meetDiscover ||
            (target.path == AppRoutes.meetSafety && !access.suspended))) {
      return meetRedirect(target.path, access) ?? target.toString();
    }
    return landing;
  }
  // The safety centre works for everybody in Meet, suspended included.
  if (loc == AppRoutes.meetSafety) return null;
  if (landing == AppRoutes.meetWelcome) {
    return loc == AppRoutes.meetWelcome ? null : AppRoutes.meetWelcome;
  }
  if (loc == AppRoutes.meetWelcome) return landing;
  // Onboarding stays open while it is under way: the first photo already
  // moves the profile to pending review.
  if (loc == AppRoutes.meetOnboarding) return null;
  if (landing == AppRoutes.meetOnboarding) return landing;
  if (access.suspended) {
    return loc == AppRoutes.meetMeBlocked ? null : landing;
  }
  final MeetFeature? needs = switch (loc) {
    _ when loc.startsWith('/meet/statuses') => MeetFeature.statuses,
    _ when loc.startsWith('/meet/games') => MeetFeature.games,
    _ when loc.startsWith('/meet/chats/') => MeetFeature.chat,
    AppRoutes.meetMeVerify => MeetFeature.photoVerification,
    AppRoutes.meetMeVip => MeetFeature.vip,
    _ => null,
  };
  if (needs != null && !access.has(needs)) return AppRoutes.meetDiscover;
  return null;
}
