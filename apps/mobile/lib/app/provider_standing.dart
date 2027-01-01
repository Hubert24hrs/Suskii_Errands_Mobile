import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'provider_kyc.dart';
import 'providers.dart';

/// Asks the server how the account's provider verification stands, and has
/// the app read its own copies again when it has moved on (V7).
///
/// The app holds two copies: the profile read at sign in, which the router
/// and the Profile page go by, and the one in the start-up data. Staff decide
/// on the server, so the app went on with the old answer until it was
/// restarted.
///
/// It asks first, rather than dropping both copies and reading them again: a
/// profile that cannot be read reads as a session without one, which would
/// reset the app under a half-filled form whenever the network is away.
class ProviderStanding {
  ProviderStanding(this._ref);

  final Ref _ref;
  Future<void>? _running;
  bool _again = false;

  /// Done once the app holds what the server said. Never fails: without an
  /// answer, what the app holds stands. Asked while already asking, it asks
  /// once more, because the answer on its way may be from before the news.
  Future<void> refresh() {
    _again = true;
    return _running ??= _run().whenComplete(() => _running = null);
  }

  Future<void> _run() async {
    while (_again && _ref.mounted) {
      _again = false;
      await _read();
    }
  }

  Future<void> _read() async {
    try {
      final now =
          (await _ref
                  .read(bootstrapRepositoryProvider)
                  .getBootstrap(
                    countryCode: _ref.read(selectedCountryProvider),
                  ))
              .user;
      if (now == null || !_ref.mounted) return;
      final signedIn = _ref.read(authStateProvider).value?.user;
      if (signedIn?.id == now.id &&
          signedIn?.providerVerification != now.providerVerification) {
        _ref.invalidate(authStateProvider);
      }
      final started = _ref.read(bootstrapProvider).value?.user;
      if (started?.id == now.id &&
          (started?.providerVerification != now.providerVerification ||
              started?.providerStatus != now.providerStatus)) {
        _ref.invalidate(bootstrapProvider);
      }
      await _ref.read(authStateProvider.future);
      if (!_ref.mounted) return;
      await _ref.read(bootstrapProvider.future);
    } on Object {
      return;
    }
  }
}

final providerStandingProvider = Provider<ProviderStanding>(
  ProviderStanding.new,
);

/// The signed-in person while staff may still decide about them: a provider
/// by their own choice, or with an application under way, and not verified as
/// far as the app knows. Null for everybody else, who are never asked about.
final _applicantProvider = Provider<String?>((ref) {
  if (ref.watch(sessionUserIdProvider) == null) return null;
  final signedIn = ref.watch(authStateProvider).value?.user;
  final started = ref.watch(bootstrapProvider).value?.user;
  final me = signedIn ?? started;
  if (me == null || me.providerVerification == VerificationStatus.verified) {
    return null;
  }
  final applied =
      me.signupRole == UserMode.provider ||
      (started ?? me).effectiveProviderStatus != ProviderStatus.notRegistered;
  return applied ? me.id : null;
});

/// Whether the signed-in person is approved, as far as the app knows.
final _approvedProvider = Provider<bool>((ref) {
  if (ref.watch(sessionUserIdProvider) == null) return false;
  final me =
      ref.watch(authStateProvider).value?.user ??
      ref.watch(bootstrapProvider).value?.user;
  return me?.providerVerification == VerificationStatus.verified;
});

/// Opens provider mode in the running app once staff have approved the
/// person: when the notice arrives, and when they come back to the app, which
/// is where a notice shown by the phone brings them.
///
/// Somebody approved is asked about when they come back, and not each time:
/// staff can take an approval back.
class ProviderStandingScope extends ConsumerStatefulWidget {
  const ProviderStandingScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<ProviderStandingScope> createState() =>
      _ProviderStandingScopeState();
}

class _ProviderStandingScopeState extends ConsumerState<ProviderStandingScope> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<AppNotification>? _notices;

  /// When somebody approved was last asked about, and how often that is done
  /// at most.
  DateTime? _askedAt;
  static const Duration _seldom = Duration(minutes: 5);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (ref.read(_applicantProvider) != null) {
          _refresh();
        } else if (ref.read(_approvedProvider)) {
          _askNowAndThen();
        }
      },
    );
    ref.listenManual(
      _applicantProvider,
      (_, applicant) => _listenFor(applicant),
      fireImmediately: true,
    );
  }

  void _listenFor(String? applicant) {
    unawaited(_notices?.cancel());
    _notices = null;
    if (applicant == null) return;
    // The whole list comes again with every change to it.
    final seen = <String>{};
    _notices = ref
        .read(bootstrapRepositoryProvider)
        .watchNotifications()
        .listen((notice) {
          // What `decide_kyc_step` links to.
          if (notice.deeplink == '/verify' && seen.add(notice.id)) _refresh();
        }, onError: (Object _) {});
  }

  void _askNowAndThen() {
    final now = clock.now();
    final last = _askedAt;
    if (last != null && now.difference(last) < _seldom) return;
    _askedAt = now;
    unawaited(ref.read(providerStandingProvider).refresh());
  }

  void _refresh() {
    // The page of the documents too, where it is the one that is open.
    ref
      ..invalidate(providerKycProfileProvider)
      ..invalidate(providerKycGlanceProvider);
    unawaited(ref.read(providerStandingProvider).refresh());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_notices?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
