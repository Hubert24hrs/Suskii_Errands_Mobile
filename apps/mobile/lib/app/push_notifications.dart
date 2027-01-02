import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'error_l10n.dart';
import 'id_labels.dart';
import 'job_alerts.dart';
import 'meet_labels.dart';
import 'provider_standing.dart';
import 'providers.dart';
import 'router.dart';

/// Push notifications (Android, FCM). The server decides who is told what
/// (`private.notify`) and sends a push that names nothing: the brand, a
/// generic line, and an id the app uses to open the right screen. This file
/// gets the device a token, tells the server, and routes a tap.

/// The slice of Firebase Messaging the app uses, so tests can stand in for it.
abstract interface class PushMessaging {
  Future<bool> requestPermission();
  Future<String?> token();
  Stream<String> get tokenRefreshes;
  Future<void> deleteToken();

  /// The push that launched the app from a cold start, if any. A platform
  /// may describe the same launch again on every call, for as long as the
  /// process lives.
  Future<Map<String, String>?> launchTap();

  /// Pushes tapped while the app was in memory.
  Stream<Map<String, String>> get taps;

  /// Pushes that come while the app is open, when Android shows nothing
  /// itself, apart from those that ring (job_alerts.dart).
  Stream<Map<String, String>> get arrivals;
}

// firebase_messaging 16, not 17: 17 brings Firebase's iOS SDK 13, which needs
// gtm-session-fetcher 4 while google_sign_in_ios still needs 3, so the iOS
// build cannot resolve. 17 also moves from registration tokens to Firebase
// Installation IDs; when google_sign_in moves, upgrade and switch the server
// (supabase/functions/_shared/notifications/fcm.ts) in the same change.
class FirebasePushMessaging implements PushMessaging {
  FirebasePushMessaging({this.jobAlerts});

  /// Job alerts shown while the app was open (job_alerts.dart, ADR-0059): a
  /// tap on one is routed exactly like a tap on the push itself.
  final JobAlerts? jobAlerts;

  FirebaseMessaging get _m => FirebaseMessaging.instance;

  @override
  Future<bool> requestPermission() async {
    final settings = await _m.requestPermission();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  @override
  Future<String?> token() => _m.getToken();

  @override
  Stream<String> get tokenRefreshes => _m.onTokenRefresh;

  @override
  Future<void> deleteToken() => _m.deleteToken();

  @override
  Future<Map<String, String>?> launchTap() async {
    final message = await _m.getInitialMessage();
    if (message != null) return _strings(message.data);
    return jobAlerts?.launchTap();
  }

  @override
  Stream<Map<String, String>> get taps => withJobAlertTaps(
    FirebaseMessaging.onMessageOpenedApp.map((m) => _strings(m.data)),
    jobAlerts?.taps,
  );

  @override
  Stream<Map<String, String>> get arrivals => FirebaseMessaging.onMessage
      .where((m) => jobAlerts == null || !isJobAlert(m.data))
      .map((m) => _strings(m.data));

  static Map<String, String> _strings(Map<String, dynamic> data) =>
      data.map((k, v) => MapEntry(k, '$v'));
}

/// Starts Firebase when this build carries its four public identifiers.
/// Returns the messaging handle, or null when push is not configured or
/// Firebase would not start (the app works without it).
Future<PushMessaging?> initializePush(AppConfig config) async {
  if (!config.hasPush) return null;
  try {
    await Firebase.initializeApp(
      options: FirebaseOptions(
        apiKey: config.firebaseApiKey,
        appId: config.firebaseAppId,
        messagingSenderId: config.firebaseMessagingSenderId,
        projectId: config.firebaseProjectId,
      ),
    );
    // The app's first frame waits for this, so a plugin that never answers
    // must not hold the splash screen: past five seconds the app starts
    // without foreground job alerts, and pushes still ring from the channel.
    return FirebasePushMessaging(
      jobAlerts: await JobAlerts.start().timeout(
        const Duration(seconds: 5),
        onTimeout: () => null,
      ),
    );
  } on Object {
    return null;
  }
}

/// Null in tests, mock builds and builds without Firebase.
final pushMessagingProvider = Provider<PushMessaging?>((ref) => null);

/// A Meet push (design §6.9). The server writes only these shapes; ids are
/// checked, and anything else opens Meet itself, which decides between
/// today's meet-ups page and the Meet shell. A legacy `/meet/<uuid>` is a
/// meet-up.
String _meetRoute(List<String> parts) {
  bool isId(String s) => RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(s);
  final second = parts.length > 1 ? parts[1] : null;
  final third = parts.length > 2 ? parts[2] : null;
  switch (second) {
    case 'chats' when third != null && isId(third):
      return AppRoutes.meetChatPath(third);
    case 'matches' when third != null && isId(third):
      return AppRoutes.meetMatchPath(third);
    case 'statuses' when third != null && isId(third):
      return AppRoutes.meetStatusPath(third);
    case 'events' when third != null && isId(third):
      return AppRoutes.meetDetailPath(third);
    case 'likes':
      return AppRoutes.meetLikes;
    case 'requests':
      return AppRoutes.meetRequests;
    case 'me' when third == 'photos':
      return AppRoutes.meetMePhotos;
    case 'me' when third == 'verify':
      return AppRoutes.meetMeVerify;
    case 'me':
      return AppRoutes.meetMe;
    case final String id when parts.length == 2 && isId(id):
      return AppRoutes.meetDetailPath(id);
  }
  return AppRoutes.meet;
}

/// The side [link] belongs to, or null when it does not say. `/requests` and
/// `/jobs` are only ever sent to the customer of an errand; its provider gets
/// `/provider/jobs`. `/chat` and `/calls` go to either side of a job, so they
/// say nothing about which mode the person needs, and neither do the checks
/// of somebody's documents and payout accounts, which open in both.
UserMode? _sideOf(String? link) =>
    switch (Uri.tryParse(link ?? '')?.pathSegments) {
      ['provider', 'documents', ...] || ['earnings', 'payout-accounts'] => null,
      ['provider' || 'earnings' || 'offers' || 'business', ...] =>
        UserMode.provider,
      ['requests' || 'jobs', ...] => UserMode.customer,
      _ => null,
    };

/// The errand a job alert rang for (`/provider/requests/<id>`), or null.
String? _alertedErrand(String? link) =>
    switch (Uri.tryParse(link ?? '')?.pathSegments) {
      ['provider', 'requests', final String id]
          when RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(id) =>
        id,
      _ => null,
    };

/// The errand of the job alert just tapped, until the provider's list has
/// opened it (provider_feed_page.dart).
final alertedErrandProvider = NotifierProvider<AlertedErrand, String?>(
  AlertedErrand.new,
);

class AlertedErrand extends Notifier<String?> {
  @override
  String? build() {
    // The alert was meant for whoever was signed in.
    ref.watch(sessionUserIdProvider);
    return null;
  }

  void open(String errandId) => state = errandId;

  void done() => state = null;
}

/// The app route for a server deep link (`private.notify`'s `p_deep_link`).
/// Server links name the thing (`/jobs/<request id>`), not a screen, so the
/// same push opens the customer or the provider view by the current mode.
/// Anything unrecognised, and a provider's page for somebody who cannot open
/// it, is the home screen rather than a dead end.
String routeForPushLink(String? link, UserMode mode, {String? requestId}) {
  final provider = mode == UserMode.provider;
  final home = provider ? AppRoutes.providerFeed : AppRoutes.customerHome;
  if (link == null || !link.startsWith('/')) return home;
  final parts = Uri.parse(link).pathSegments;
  if (parts.isEmpty) return home;
  final id = parts.length > 1 ? parts[1] : null;
  final validId = id != null && RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(id);
  switch (parts.first) {
    case 'calls':
      // The link names the call; the push carries its job. Opening the call
      // screen answers it: start_call hands the person being rung their call.
      final job = requestId;
      if (job == null || !RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(job)) {
        return home;
      }
      return provider
          ? '/provider/jobs/$job/call'
          : '/customer/requests/$job/call';
    case 'jobs':
      if (!validId) return home;
      return provider ? '/provider/jobs/$id' : '/customer/requests/$id';
    case 'requests':
      return validId && !provider ? '/customer/requests/$id' : home;
    case 'chat':
      if (!validId) return home;
      return provider
          ? '/provider/jobs/$id/chat'
          : '/customer/requests/$id/chat';
    case 'provider':
      if (parts.length > 1 && parts[1] == 'documents') {
        return AppRoutes.providerKyc;
      }
      if (parts.length > 2 && parts[1] == 'jobs' && provider) {
        final jobId = parts[2];
        return RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(jobId)
            ? '/provider/jobs/$jobId'
            : AppRoutes.providerJobs;
      }
      return home;
    case 'meet':
      return _meetRoute(parts);
    case 'support':
      return validId ? '/customer/support/$id' : AppRoutes.customerSupport;
    // Either side, in either mode: the page itself works out which side
    // the person is on.
    case 'disputes':
      return validId ? AppRoutes.disputeDetailPath(id) : AppRoutes.disputes;
    // Anybody can withdraw referral money, and a customer sees it in their
    // wallet.
    case 'earnings':
      if (id == 'payout-accounts') return AppRoutes.payoutAccounts;
      return provider ? AppRoutes.providerEarnings : AppRoutes.customerWallet;
    case 'offers':
      return provider ? AppRoutes.providerOffers : home;
    case 'referrals':
      return AppRoutes.customerReferrals;
    case 'business':
      return provider ? AppRoutes.providerOrg : home;
    // Sent by `decide_kyc_step`, and every step a person can send today is a
    // provider's: the notice opens the list it is about, in either mode.
    case 'verify':
      return AppRoutes.providerKyc;
    case 'account':
      return provider ? AppRoutes.providerProfile : AppRoutes.customerProfile;
    case 'settings':
      return AppRoutes.customerSettings;
  }
  return home;
}

/// What a push that comes while the app is open says there. The push carries
/// no names and no amounts, and neither do these words: the page it opens
/// has them.
String pushNoticeText(AppLocalizations l10n, Map<String, String> data) {
  final title = data['title_key'] ?? '';
  switch (title) {
    case 'notification.request.expired.title':
      return l10n.pushErrandClosed;
    case 'notification.request.scheduled_failed.title':
      return l10n.pushErrandNotPublished;
    case 'notification.payout.delayed.title':
      return l10n.pushPayoutDelayed;
  }
  return switch (data['kind']) {
    'request_matched' => l10n.pushNewErrand,
    'offer_received' => l10n.pushOfferReceived,
    'offer_countered' => l10n.pushOfferCountered,
    'offer_accepted' => l10n.pushOfferAccepted,
    'offer_expired' => l10n.pushOfferLost,
    'job_assigned' => l10n.pushJobAssigned,
    'job_status' => l10n.pushJobStatus,
    'chat_message' => l10n.pushChatMessage,
    'rating_received' => l10n.pushRatingReceived,
    'call_missed' => l10n.pushCallMissed,
    _ => switch (noticeWords(l10n, title)) {
      (:final title, :final body) => '$title. $body',
      null => MeetLabels.notification(l10n, title) ?? l10n.pushOther,
    },
  };
}

/// Registers this install's token for the signed-in person, keeps it fresh,
/// and drops it on sign-out so the next person on the handset never gets the
/// last one's alerts.
class PushRegistration {
  PushRegistration({
    required this.messaging,
    required this.prefs,
    required this.register,
    required this.navigate,
    this.announce,
  });

  final PushMessaging messaging;
  final SharedPreferences prefs;

  /// Calls `register_device` with this install's fingerprint and the token.
  final Future<void> Function(String fingerprint, String token) register;
  final void Function(Map<String, String> data) navigate;

  /// Says a push that came while the app is open.
  final void Function(Map<String, String> data)? announce;

  static const _installIdKey = 'push.install_id';
  static const _askedKey = 'push.permission_asked';

  StreamSubscription<String>? _refreshes;
  StreamSubscription<Map<String, String>>? _taps;
  StreamSubscription<Map<String, String>>? _arrivals;
  bool _launchFollowed = false;

  /// Not a hardware identifier: a random id minted once per install, so the
  /// server can keep one row per handset without the app reading anything
  /// that identifies the phone.
  String get fingerprint {
    final existing = prefs.getString(_installIdKey);
    if (existing != null) return 'install:$existing';
    final id = newIdempotencyKey();
    unawaited(prefs.setString(_installIdKey, id));
    return 'install:$id';
  }

  Future<void> signedIn() async {
    _taps ??= messaging.taps.listen(navigate);
    _arrivals ??= messaging.arrivals.listen(announce);
    // Before the network calls below, so that a failed one cannot lose it.
    // Once: the launch belongs to the process, not to a session, and a later
    // sign-in without a restart, perhaps as somebody else, must not be sent
    // to the first one's notification again (audit 2026-12-19, B.7).
    if (!_launchFollowed) {
      _launchFollowed = true;
      final launch = await messaging.launchTap();
      if (launch != null) navigate(launch);
    }
    // Asked once, just after the first sign-in, rather than on first launch
    // before the person knows what the app will tell them about.
    if (prefs.getBool(_askedKey) != true) {
      await prefs.setBool(_askedKey, true);
      await messaging.requestPermission();
    }
    final token = await messaging.token();
    if (token != null && token.isNotEmpty) await register(fingerprint, token);
    _refreshes ??= messaging.tokenRefreshes.listen((t) {
      if (t.isNotEmpty) unawaited(register(fingerprint, t));
    });
  }

  Future<void> signedOut() async {
    await _refreshes?.cancel();
    _refreshes = null;
    await messaging.deleteToken();
  }

  Future<void> dispose() async {
    await _refreshes?.cancel();
    await _taps?.cancel();
    await _arrivals?.cancel();
  }
}

/// Opens what a tapped notification is about.
Future<void> followPushTap(Ref ref, Map<String, String> data) =>
    ref.read(_pushTapsProvider)._follow(data);

/// Says, on the page that is open, what a push that came meanwhile is about.
void announcePush(Ref ref, Map<String, String> data) =>
    ref.read(_pushTapsProvider)._announce(data);

final _pushTapsProvider = Provider<_PushTaps>(_PushTaps.new);

/// The tap being followed. A newer one replaces it, and so does another
/// person: it was meant for whoever was signed in.
class _PushTaps {
  _PushTaps(this._ref);

  final Ref _ref;
  Object? _tap;

  Future<void> _follow(Map<String, String> data) async {
    final person = _ref.read(sessionUserIdProvider);
    if (person == null) return;
    final tap = _tap = Object();
    bool dropped() =>
        !_ref.mounted || !identical(_tap, tap) || !_signedInAs(person);

    await _started();
    if (dropped()) return;

    final link = data['deep_link'];
    final side = _sideOf(link);
    if (side != null && _ref.read(modeControllerProvider) != side) {
      final provider = side == UserMode.provider;
      // A provider approved since the app last looked still reads as not
      // verified here, and the first job alert can come before the app knows.
      if (provider && !_verified) {
        await _ref.read(providerStandingProvider).refresh();
      }
      if (dropped()) return;
      if (!provider || _verified) {
        try {
          await _ref.read(modeControllerProvider.notifier).switchMode(side);
        } on Object catch (error) {
          if (!dropped()) _sayFailed(error, side);
          return;
        }
        if (dropped()) return;
      }
    }

    final route = routeForPushLink(
      link,
      _ref.read(modeControllerProvider),
      requestId: data['request_id'],
    );
    final errand = _alertedErrand(link);
    if (errand != null && route == AppRoutes.providerFeed) {
      // The list on the phone can be older than the alert.
      _ref
        ..invalidate(nearbyRequestsProvider)
        ..read(alertedErrandProvider.notifier).open(errand);
    }
    if (_isOpen(route)) return;
    // A tap on one of the app's own notifications is the app's navigation:
    // a call notification answers the call (see InAppLaunch).
    _ref.read(goOnProvider)(route, extra: const InAppLaunch());
  }

  /// Not said on the page it is about, which shows it already.
  Future<void> _announce(Map<String, String> data) async {
    if (_ref.read(sessionUserIdProvider) == null) return;
    if (data['title_key'] == kycApprovedTitleKey) {
      // The server says it for each half of an ID, and the person is verified
      // with the last one only.
      await _ref.read(providerStandingProvider).refresh();
      if (!_ref.mounted || !_verified) return;
    }
    if (data['title_key'] == kycRejectedTitleKey) {
      // It comes as well when an approval is taken back, and Profile went on
      // saying "Verified". What the notice says does not depend on it.
      unawaited(_ref.read(providerStandingProvider).refresh());
    }
    final link = data['deep_link'];
    final open = routeForPushLink(
      link,
      _sideOf(link) ?? _ref.read(modeControllerProvider),
      requestId: data['request_id'],
    );
    if (link != null && _isOpen(open)) return;
    final context = _ref
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentContext;
    if (context == null || !context.mounted) return;
    final l10n = AppLocalizations.of(context);
    showSNotice(
      context,
      pushNoticeText(l10n, data),
      actionLabel: link == null ? null : l10n.pushNoticeOpen,
      onAction: () => unawaited(_follow(data)),
    );
  }

  /// The signed-in person's start-up data. The tap that starts the app gets
  /// here first, and until the data is in, the router holds the splash and
  /// would drop the tap, and the mode is not known (C7).
  Future<void> _started() async {
    final started = Completer<void>();
    // On the container: this provider is only ever read, and Riverpod holds
    // back what the own listeners of such a provider would hear.
    final waiting = _ref.container.listen(bootstrapProvider, (_, boot) {
      final me = boot.value?.user?.id;
      if (me != null && _signedInAs(me) && !started.isCompleted) {
        started.complete();
      }
    }, fireImmediately: true);
    await started.future;
    waiting.close();
  }

  /// An empty id is a session whose profile could not be read, so it could be
  /// anybody's and passes for the person asked about.
  bool _signedInAs(String person) {
    final now = _ref.read(sessionUserIdProvider);
    return now != null && (now == person || now.isEmpty || person.isEmpty);
  }

  /// As the router reads it, which decides whether provider pages open.
  bool get _verified =>
      (_ref.read(authStateProvider).value?.user ??
              _ref.read(bootstrapProvider).value?.user)
          ?.providerVerification ==
      VerificationStatus.verified;

  /// Already on screen: opening it again would only throw away what is typed
  /// there. What a page was opened with (`?firstRun=1`) makes it no other page.
  bool _isOpen(String route) {
    final router = _ref.read(routerProvider);
    final at = router.routerDelegate.currentConfiguration;
    return at.isNotEmpty &&
        !at.isError &&
        router.state.uri.path == Uri.parse(route).path;
  }

  void _sayFailed(Object error, UserMode side) {
    final context = _ref
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentContext;
    if (context == null || !context.mounted) return;
    final l10n = AppLocalizations.of(context);
    final reason = localizedError(l10n, error);
    showSToast(
      context,
      side == UserMode.provider
          ? l10n.providerAlertFailed(reason)
          : l10n.customerAlertFailed(reason),
      isError: true,
    );
  }
}

final pushRegistrationProvider = Provider<PushRegistration?>((ref) {
  final messaging = ref.watch(pushMessagingProvider);
  final gateway = ref.watch(supabaseGatewayProvider);
  if (messaging == null || gateway == null) return null;
  final version = RegExp(r'^\d+\.\d+\.\d+')
      .stringMatch(ref.watch(appVersionProvider));
  final registration = PushRegistration(
    messaging: messaging,
    prefs: ref.watch(sharedPreferencesProvider),
    register: (fingerprint, token) =>
        gateway.rpc('register_device', <String, Object?>{
          'p_platform': 'android',
          'p_fingerprint': fingerprint,
          'p_app_version': version,
          'p_push_token': token,
        }),
    navigate: (data) => unawaited(followPushTap(ref, data)),
    announce: (data) => announcePush(ref, data),
  );
  ref.onDispose(registration.dispose);
  return registration;
});

/// Follows the session: registers on sign-in, unregisters on sign-out.
class PushNotificationsScope extends ConsumerStatefulWidget {
  const PushNotificationsScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<PushNotificationsScope> createState() =>
      _PushNotificationsScopeState();
}

class _PushNotificationsScopeState
    extends ConsumerState<PushNotificationsScope> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<String?>(sessionUserIdProvider, (previous, next) {
      final registration = ref.read(pushRegistrationProvider);
      if (registration == null) return;
      if (next != null && next.isNotEmpty && next != previous) {
        unawaited(registration.signedIn().catchError((Object _) {}));
      } else if (next == null && previous != null) {
        unawaited(registration.signedOut().catchError((Object _) {}));
      }
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
