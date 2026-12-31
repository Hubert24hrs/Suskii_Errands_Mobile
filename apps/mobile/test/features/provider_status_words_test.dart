import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// Pending, Verified and Rejected (owner, 2026-12-30), and before them what is
/// missing. Profile said "Waiting for our review" where the page of the
/// documents said "In review", and to somebody whose photo was missing only
/// that they had to finish.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final line = find.widgetWithText(ListTile, l10n.providerStatusLabel);

  Future<TestApp> open(
    WidgetTester tester,
    ProviderStatus status,
    List<KycStep> steps, {
    KycStepStatus overall = KycStepStatus.inProgress,
  }) => openKyc(
    tester,
    steps,
    overall: overall,
    submitted: DateTime.utc(2100),
    prepare: (app) {
      final me = app.behavior.currentUserId;
      app.database.users[me] = app.database.users[me]!.copyWith(
        providerStatus: status,
        providerVerification: switch (status) {
          ProviderStatus.approved => VerificationStatus.verified,
          ProviderStatus.rejected => VerificationStatus.rejected,
          ProviderStatus.pendingApproval => VerificationStatus.inReview,
          _ => VerificationStatus.pending,
        },
      );
    },
  );

  Future<void> onProfile(WidgetTester tester, TestApp app, String word) async {
    await goTo(tester, app, AppRoutes.customerProfile);
    await reveal(tester, line);
    expect(
      find.descendant(of: line, matching: find.text(word)),
      findsOneWidget,
    );
  }

  const waiting = KycStepStatus.inReview;
  const none = KycStepStatus.notStarted;
  for (final (
        ProviderStatus status,
        List<KycStep> steps,
        KycStepStatus overall,
        String word,
      )
      in <(ProviderStatus, List<KycStep>, KycStepStatus, String)>[
        (ProviderStatus.pendingVerification, idNotStarted, none, 'Not started'),
        (
          ProviderStatus.pendingVerification,
          idHalves(KycStepStatus.inProgress, none),
          KycStepStatus.inProgress,
          'Your photo is missing',
        ),
        // Everything is there and the server was not told yet.
        (
          ProviderStatus.pendingVerification,
          idHalves(waiting, waiting),
          KycStepStatus.inProgress,
          'Pending',
        ),
        (
          ProviderStatus.pendingApproval,
          idHalves(waiting, waiting),
          waiting,
          'Pending',
        ),
        (
          ProviderStatus.approved,
          idHalves(KycStepStatus.verified, KycStepStatus.verified),
          KycStepStatus.verified,
          'Verified',
        ),
        (
          ProviderStatus.rejected,
          idHalves(waiting, KycStepStatus.rejected),
          KycStepStatus.rejected,
          'Rejected',
        ),
      ]) {
    testWidgets('$word (${status.name}) on both pages', (tester) async {
      final app = await open(tester, status, steps, overall: overall);
      expect(
        find.descendant(of: idTile, matching: find.text(word)),
        findsOneWidget,
      );
      await onProfile(tester, app, word);
      await tapOn(tester, line);
      expect(
        app.container.read(routerProvider).state.uri.path,
        AppRoutes.providerKyc,
      );
      await app.dispose(tester);
    });
  }

  testWidgets('a country that asks for one half has the words from before', (
    tester,
  ) async {
    final app = await open(tester, ProviderStatus.pendingVerification, [
      kycStep(KycStepKind.governmentId, none),
    ]);
    await onProfile(tester, app, l10n.providerStatusPendingVerification);
    await app.dispose(tester);
  });

  testWidgets('and so has a profile that cannot tell', (tester) async {
    final app = await open(
      tester,
      ProviderStatus.pendingVerification,
      idNotStarted,
      overall: none,
    );
    app.behavior.offline = true;
    await onProfile(tester, app, l10n.providerStatusPendingVerification);
    app.behavior.offline = false;
    await app.dispose(tester);
  });
}
