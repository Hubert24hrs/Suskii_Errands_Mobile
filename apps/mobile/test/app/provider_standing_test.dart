import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';
import '../support/kyc.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// V7: staff approved a provider and the open app went on with provider mode
/// locked, until it was restarted or the sign in renewed itself.
void main() {
  late _CountingBootstrap bootstrap;

  /// Both as the server gives them: the start-up data has a word of its own.
  void standing(TestApp app, VerificationStatus status) {
    final me = app.behavior.currentUserId;
    final now = app.database.users[me]!.copyWith(
      providerVerification: status,
      providerStatus: null,
    );
    app.database.users[me] = now.copyWith(
      providerStatus: now.effectiveProviderStatus,
    );
  }

  Future<TestApp> onProfile(
    WidgetTester tester,
    VerificationStatus status,
  ) async {
    final app = await TestApp.pump(
      tester,
      overrides: <Override>[
        bootstrapRepositoryProvider.overrideWith(
          (Ref ref) => bootstrap = _CountingBootstrap(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    standing(app, status);
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.customerProfile);
    await settle(tester);
    return app;
  }

  Future<void> comeBack(WidgetTester tester) async {
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  /// What the server writes with each decision, and what watching the inbox
  /// brings: the whole list again, the old ones included.
  Future<void> notice(
    WidgetTester tester,
    TestApp app, {
    String link = '/verify',
    String id = 'n-1',
  }) async {
    app.database.notificationEvents.add(
      AppNotification(
        id: id,
        kind: 'kyc',
        title: '',
        body: '',
        read: false,
        createdAt: DateTime.utc(2026, 12, 22),
        deeplink: link,
      ),
    );
    await settle(tester);
  }

  testWidgets('the notice of an approval opens provider mode', (tester) async {
    final app = await onProfile(tester, VerificationStatus.inReview);
    expect(find.text(l10n.modeProviderLocked), findsOneWidget);
    expect(find.text(l10n.modeSwitchToProvider), findsNothing);
    expect(statusOnProfile('Pending'), findsOneWidget);

    standing(app, VerificationStatus.verified);
    await notice(tester, app);
    expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
    expect(find.text(l10n.modeProviderLocked), findsNothing);
    expect(statusOnProfile('Verified'), findsOneWidget);

    // The switch it offers opens the provider's own pages, not the form.
    await tester.tap(find.text(l10n.modeSwitchToProvider));
    await settle(tester);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      startsWith('/provider/'),
    );
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      isNot(AppRoutes.providerOnboarding),
    );
    await app.dispose(tester);
  });

  testWidgets('and so does coming back to the app', (tester) async {
    final app = await onProfile(tester, VerificationStatus.inReview);
    standing(app, VerificationStatus.verified);
    await comeBack(tester);
    expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a decision not made yet is asked for once a notice', (
    tester,
  ) async {
    final app = await onProfile(tester, VerificationStatus.inReview);
    final before = bootstrap.calls;
    await notice(tester, app);
    await notice(tester, app);
    expect(bootstrap.calls, before + 1);
    // Of the two steps, the next one is news.
    await notice(tester, app, id: 'n-2');
    expect(bootstrap.calls, before + 2);
    await notice(tester, app, id: 'n-3', link: '/provider/jobs/x');
    expect(bootstrap.calls, before + 2);
    expect(find.text(l10n.modeProviderLocked), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('somebody who only orders is not asked about', (tester) async {
    final app = await onProfile(tester, VerificationStatus.unverified);
    final before = bootstrap.calls;
    await comeBack(tester);
    await notice(tester, app);
    expect(bootstrap.calls, before);
    await app.dispose(tester);
  });

  // Staff can take an approval back, and Profile went on saying "Verified".
  testWidgets('a verified provider is asked about when they come back, and '
      'not each time', (tester) async {
    final app = await onProfile(tester, VerificationStatus.verified);
    expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
    final before = bootstrap.calls;
    await notice(tester, app);
    expect(bootstrap.calls, before);
    await comeBack(tester);
    expect(bootstrap.calls, before + 1);
    standing(app, VerificationStatus.rejected);
    await comeBack(tester);
    expect(bootstrap.calls, before + 1);
    expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
    expect(statusOnProfile('Verified'), findsOneWidget);

    await tester.pump(const Duration(minutes: 5));
    await comeBack(tester);
    expect(statusOnProfile('Rejected'), findsOneWidget);
    expect(find.text(l10n.modeProviderLocked), findsOneWidget);
    expect(find.text(l10n.modeSwitchToProvider), findsNothing);
    expect(app.container.read(sessionUserIdProvider), 'user-ada');
    await app.dispose(tester);
  });

  testWidgets('coming back with no network leaves the person where they were', (
    tester,
  ) async {
    final app = await onProfile(tester, VerificationStatus.inReview);
    app.container.read(routerProvider).go(AppRoutes.providerKyc);
    await settle(tester);
    app.behavior.offline = true;
    await comeBack(tester);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.providerKyc,
    );
    expect(app.container.read(sessionUserIdProvider), 'user-ada');

    // And the next time there is one, it is asked again.
    app.behavior.offline = false;
    standing(app, VerificationStatus.verified);
    await comeBack(tester);
    app.container.read(routerProvider).go(AppRoutes.customerProfile);
    await settle(tester);
    expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
    await app.dispose(tester);
  });
}

class _CountingBootstrap extends MockBootstrapRepository {
  _CountingBootstrap(super.db, super.behavior);

  int calls = 0;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) {
    calls++;
    return super.getBootstrap(countryCode: countryCode);
  }
}
