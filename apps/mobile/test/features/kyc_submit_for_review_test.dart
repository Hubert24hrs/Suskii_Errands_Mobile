import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Holds the answer to a submission until it is let go.
class _SlowKyc extends MockProviderKycRepository {
  _SlowKyc(super.db, super.behavior, this.answer);

  final Completer<void> answer;

  @override
  Future<ProviderKycProfile> submitForReview({
    required String idempotencyKey,
  }) async {
    await answer.future;
    return super.submitForReview(idempotencyKey: idempotencyKey);
  }
}

/// P2 (phone test, 2026-12-22): "Submit for review" gave no sign that it was
/// working, and the home went on asking for the documents until a restart.
void main() {
  // By its label, not its text: a busy button draws a spinner instead.
  final submit = find.byWidgetPredicate(
    (w) => w is SButton && w.label == l10n.kycSubmitForReview,
  );
  final reminder = find.byKey(const ValueKey<String>('home.providerReminder'));

  /// A provider with every document filed, and none of it sent yet.
  Future<TestApp> filed(WidgetTester tester, Completer<void> answer) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      size: const Size(390, 2400),
      overrides: <Override>[
        providerKycRepositoryProvider.overrideWith(
          (ref) => _SlowKyc(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            answer,
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    final id = app.behavior.currentUserId;
    final profile = await app.run(
      tester,
      () => app.container.read(providerKycRepositoryProvider).getKycProfile(),
    );
    app.database.kycProfiles[id] = profile.copyWith(
      overallStatus: KycStepStatus.inProgress,
      submittedForReviewAt: null,
      steps: <KycStep>[
        for (final step in profile.steps)
          step.copyWith(status: KycStepStatus.inReview),
      ],
    );
    app.database.users[id] = app.database.users[id]!.copyWith(
      signupRole: UserMode.provider,
      providerVerification: VerificationStatus.pending,
    );
    app.container.invalidate(bootstrapProvider);
    await goTo(tester, app, AppRoutes.customerHome);
    expect(reminder, findsOneWidget);
    await goTo(tester, app, AppRoutes.providerKyc);
    return app;
  }

  testWidgets('the button is busy, and the home knows without a restart', (
    tester,
  ) async {
    final answer = Completer<void>();
    final app = await filed(tester, answer);
    await tapOn(tester, submit);
    expect(tester.widget<SButton>(submit).loading, isTrue);

    answer.complete();
    await settle(tester);
    expect(tester.widget<SButton>(submit).loading, isFalse);
    expect(tester.widget<SButton>(submit).onPressed, isNull);

    await goTo(tester, app, AppRoutes.customerHome);
    expect(reminder, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the home knows too when the page was left before the answer', (
    tester,
  ) async {
    final answer = Completer<void>();
    final app = await filed(tester, answer);
    await tapOn(tester, submit);
    await goTo(tester, app, AppRoutes.customerHome);
    expect(reminder, findsOneWidget);

    answer.complete();
    await settle(tester);
    expect(reminder, findsNothing);
    await app.dispose(tester);
  });
}
