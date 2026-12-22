import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/error_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

const _job = '6f1c2a9e-1b2c-4d3e-8f90-123456789abc';
const _jobPage = '/provider/jobs/$_job';

final _follow = Provider<void Function(Map<String, String>)>(
  (ref) =>
      (data) => followPushTap(ref, data).ignore(),
);

/// V6: an alert for a provider opened the customer's home while the app was
/// in customer mode, and one that started the app was swallowed by the
/// splash.
void main() {
  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;
  UserMode mode(TestApp app) => app.container.read(modeControllerProvider);

  Future<void> tap(WidgetTester tester, TestApp app, String link) async {
    app.container.read(_follow)(<String, String>{
      'deep_link': link,
      'request_id': _job,
    });
    await settle(tester);
  }

  void withJob(MockDatabase db) {
    db.requests[_job] = db.requests['req-p2']!.copyWith(id: _job);
    db.chats[_job] = <ChatMessage>[
      for (final ChatMessage m in db.chats['req-2']!) m.copyWith(jobId: _job),
    ];
  }

  void standing(TestApp app, VerificationStatus status) {
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      providerVerification: status,
    );
  }

  Future<TestApp> open(
    WidgetTester tester, {
    VerificationStatus provider = VerificationStatus.verified,
  }) async {
    final app = await TestApp.pump(tester);
    withJob(app.database);
    standing(app, provider);
    await signInThroughUi(tester);
    expect(path(app), AppRoutes.customerHome);
    return app;
  }

  /// A phone that kept its session, opened by a notification: signed in at
  /// once, with the start-up data still [wait] away.
  Future<TestApp> coldStart(
    WidgetTester tester, {
    Duration wait = const Duration(seconds: 20),
  }) async {
    final app = await TestApp.pump(
      tester,
      overrides: <Override>[
        authRepositoryProvider.overrideWith(
          (Ref ref) => _Restored(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
        bootstrapRepositoryProvider.overrideWith(
          (Ref ref) => _SlowBootstrap(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            wait,
          ),
        ),
      ],
    );
    withJob(app.database);
    expect(path(app), AppRoutes.splash);
    return app;
  }

  testWidgets("a provider's alert opens its page from customer mode", (
    tester,
  ) async {
    final app = await open(tester);
    for (final (String link, String page) in <(String, String)>[
      ('/provider/jobs/$_job', _jobPage),
      ('/provider/requests/$_job', AppRoutes.providerFeed),
      ('/offers', AppRoutes.providerOffers),
      ('/earnings', AppRoutes.providerEarnings),
      ('/business', AppRoutes.providerOrg),
    ]) {
      expect(mode(app), UserMode.customer);
      await tap(tester, app, link);
      expect(path(app), page, reason: link);
      expect(mode(app), UserMode.provider, reason: link);
      await app.run(
        tester,
        () => app.container
            .read(modeControllerProvider.notifier)
            .switchMode(UserMode.customer),
      );
      app.container.read(routerProvider).go(AppRoutes.customerHome);
      await settle(tester);
    }
    await app.dispose(tester);
  });

  testWidgets('and has the feed behind it', (tester) async {
    final app = await open(tester);
    await tap(tester, app, '/provider/jobs/$_job');
    expect(path(app), _jobPage);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(path(app), AppRoutes.providerFeed);
    await app.dispose(tester);
  });

  testWidgets('an alert that can go to either side leaves the mode alone', (
    tester,
  ) async {
    final app = await open(tester);
    for (final (String link, String page) in <(String, String)>[
      ('/jobs/$_job', '/customer/requests/$_job'),
      ('/chat/$_job', '/customer/requests/$_job/chat'),
      ('/earnings/payout-accounts', AppRoutes.payoutAccounts),
      ('/disputes', AppRoutes.disputes),
      ('/support', AppRoutes.customerSupport),
      ('/verify', AppRoutes.providerKyc),
      ('/provider/documents', AppRoutes.providerKyc),
    ]) {
      await tap(tester, app, link);
      expect(path(app), page, reason: link);
      expect(mode(app), UserMode.customer, reason: link);
      expect(
        app.container.read(routerProvider).canPop(),
        isTrue,
        reason: '$link has a way back',
      );
    }
    await app.dispose(tester);
  });

  testWidgets('a switch that fails says so and leaves the page alone', (
    tester,
  ) async {
    final app = await open(tester);
    app.container.read(routerProvider).go(AppRoutes.customerRequests);
    await settle(tester);
    app.behavior.offline = true;
    await tap(tester, app, '/provider/jobs/$_job');
    expect(path(app), AppRoutes.customerRequests);
    expect(mode(app), UserMode.customer);
    expect(
      find.text(
        l10n.providerAlertFailed(
          localizedError(l10n, const AppError(ErrorCodes.network)),
        ),
      ),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('one that starts the app waits for the start-up data', (
    tester,
  ) async {
    final app = await coldStart(tester);
    await tap(tester, app, '/provider/jobs/$_job');
    expect(path(app), AppRoutes.splash);
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(path(app), _jobPage);
    expect(mode(app), UserMode.provider);
    await app.dispose(tester);
  });

  testWidgets('of two taps while the app starts, the last one is followed', (
    tester,
  ) async {
    final app = await coldStart(tester);
    await tap(tester, app, '/provider/jobs/$_job');
    await tap(tester, app, '/disputes');
    await tester.pump(const Duration(seconds: 20));
    await settle(tester);
    expect(path(app), AppRoutes.disputes);
    expect(mode(app), UserMode.customer);
    await app.dispose(tester);
  });

  testWidgets('a tap is never followed for the next person to sign in', (
    tester,
  ) async {
    final app = await coldStart(tester);
    await tap(tester, app, '/provider/jobs/$_job');
    await app.run(
      tester,
      () => app.container.read(authRepositoryProvider).signOut(),
    );
    // Tapped with nobody signed in.
    await tap(tester, app, '/provider/jobs/$_job');
    await tester.pump(const Duration(seconds: 40));
    await settle(tester);
    expect(path(app), AppRoutes.auth);
    // Somebody who could open the job, were it opened for them.
    app.behavior.currentUserId = 'user-chidi';
    standing(app, VerificationStatus.verified);
    await signInThroughUi(tester);
    await tester.pump(const Duration(seconds: 40));
    await settle(tester);
    expect(path(app), AppRoutes.customerHome);
    expect(mode(app), UserMode.customer);
    await app.dispose(tester);
  });

  testWidgets('a provider approved since the app last looked gets the job, '
      'not the set up form', (tester) async {
    final app = await open(tester, provider: VerificationStatus.inReview);
    standing(app, VerificationStatus.verified);
    await tap(tester, app, '/provider/jobs/$_job');
    expect(path(app), _jobPage);
    expect(mode(app), UserMode.provider);
    await app.dispose(tester);
  });

  testWidgets('somebody who is not a provider is not sent to set up as one', (
    tester,
  ) async {
    final app = await open(tester, provider: VerificationStatus.unverified);
    for (final (String link, String page) in <(String, String)>[
      // Money a referral earned, or a payout account of theirs.
      ('/earnings', AppRoutes.customerWallet),
      // A business that only orders.
      ('/business', AppRoutes.customerHome),
      ('/provider/jobs/$_job', AppRoutes.customerHome),
    ]) {
      await tap(tester, app, link);
      expect(path(app), page, reason: link);
    }
    await app.dispose(tester);
  });

  testWidgets('the page it names, already open, is left as it is', (
    tester,
  ) async {
    final app = await open(tester);
    await tap(tester, app, '/chat/$_job');
    final box = find.byType(TextField).last;
    await tester.enterText(box, 'On my way');
    await tap(tester, app, '/chat/$_job');
    expect(find.text('On my way'), findsOneWidget);
    await app.dispose(tester);
  });
}

/// Signed in from the start, as a phone that kept its session is.
class _Restored extends MockAuthRepository {
  _Restored(super.db, super.behavior);

  @override
  Stream<AuthState> authStateChanges() async* {
    yield AuthState(
      status: AuthStatus.signedIn,
      user: db.users[behavior.currentUserId],
    );
    yield* super.authStateChanges().skip(1);
  }
}

class _SlowBootstrap extends MockBootstrapRepository {
  _SlowBootstrap(super.db, super.behavior, this.wait);

  final Duration wait;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    await Future<void>.delayed(wait);
    return super.getBootstrap(countryCode: countryCode);
  }
}
