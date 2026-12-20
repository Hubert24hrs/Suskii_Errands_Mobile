import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'job_alerts.dart';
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

/// The app route for a server deep link (`private.notify`'s `p_deep_link`).
/// Server links name the thing (`/jobs/<request id>`), not a screen, so the
/// same push opens the customer or the provider view by the current mode.
/// Anything unrecognised opens the home screen rather than a dead end.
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
      if (parts.length > 2 && parts[1] == 'jobs') {
        final jobId = parts[2];
        return RegExp(r'^[0-9a-fA-F-]{8,64}$').hasMatch(jobId)
            ? '/provider/jobs/$jobId'
            : AppRoutes.providerJobs;
      }
      if (parts.length > 1 && parts[1] == 'documents') {
        return AppRoutes.providerKyc;
      }
      return AppRoutes.providerFeed;
    case 'meet':
      return _meetRoute(parts);
    case 'support':
      return validId ? '/customer/support/$id' : AppRoutes.customerSupport;
    // Either side, in either mode: the page itself works out which side
    // the person is on.
    case 'disputes':
      return validId ? AppRoutes.disputeDetailPath(id) : AppRoutes.disputes;
    case 'earnings':
      if (id == 'payout-accounts') return AppRoutes.payoutAccounts;
      return AppRoutes.providerEarnings;
    case 'offers':
      return AppRoutes.providerOffers;
    case 'referrals':
      return AppRoutes.customerReferrals;
    case 'business':
      return AppRoutes.providerOrg;
    // Sent by `decide_kyc_step`, and every step a person can send today is a
    // provider's: the notice opens the list it is about, in either mode.
    case 'verify':
      return AppRoutes.providerKyc;
    case 'account':
      return AppRoutes.customerProfile;
    case 'settings':
      return AppRoutes.customerSettings;
  }
  return home;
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
  });

  final PushMessaging messaging;
  final SharedPreferences prefs;

  /// Calls `register_device` with this install's fingerprint and the token.
  final Future<void> Function(String fingerprint, String token) register;
  final void Function(Map<String, String> data) navigate;

  static const _installIdKey = 'push.install_id';
  static const _askedKey = 'push.permission_asked';

  StreamSubscription<String>? _refreshes;
  StreamSubscription<Map<String, String>>? _taps;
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
    // Once: the launch belongs to the process, not to a session, and a later
    // sign-in without a restart, perhaps as somebody else, must not be sent
    // to the first one's notification again (audit 2026-12-19, B.7).
    if (!_launchFollowed) {
      _launchFollowed = true;
      final launch = await messaging.launchTap();
      if (launch != null) navigate(launch);
    }
  }

  Future<void> signedOut() async {
    await _refreshes?.cancel();
    _refreshes = null;
    await messaging.deleteToken();
  }

  Future<void> dispose() async {
    await _refreshes?.cancel();
    await _taps?.cancel();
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
    // A tap on one of the app's own notifications is the app's navigation:
    // a call notification answers the call (see InAppLaunch).
    navigate: (data) => ref
        .read(routerProvider)
        .go(
          routeForPushLink(
            data['deep_link'],
            ref.read(modeControllerProvider),
            requestId: data['request_id'],
          ),
          extra: const InAppLaunch(),
        ),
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
