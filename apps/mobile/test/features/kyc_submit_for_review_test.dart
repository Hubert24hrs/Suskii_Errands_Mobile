import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Counts how often everything is handed over.
class _Kyc extends MockProviderKycRepository {
  _Kyc(super.db, super.behavior);

  final List<String> keys = <String>[];

  /// While true this one call never reaches the server.
  bool cutOff = false;

  /// And while this is, the app does not even hear that.
  bool hangs = false;

  /// How long each look at the list takes.
  Duration listTakes = Duration.zero;

  /// Answers when it is asked and says nothing by itself, as the server's
  /// does between two readings.
  @override
  Stream<ProviderKycProfile> watchKycProfile() async* {
    if (listTakes > Duration.zero) await Future<void>.delayed(listTakes);
    yield await getKycProfile();
  }

  @override
  Future<ProviderKycProfile> submitForReview({
    required String idempotencyKey,
  }) async {
    keys.add(idempotencyKey);
    if (cutOff) throw const AppError(ErrorCodes.network);
    if (hangs) return Completer<ProviderKycProfile>().future;
    return super.submitForReview(idempotencyKey: idempotencyKey);
  }
}

/// The tap that sends the last piece also tells the server that it is all
/// (`submit_kyc_for_review`), which puts the person before an officer. Nobody
/// has to press a second button or to know that there is a second call.
void main() {
  late _Kyc kyc;
  final reminder = find.byKey(const ValueKey<String>('home.providerReminder'));

  Future<TestApp> open(
    WidgetTester tester,
    List<KycStep> steps, {
    KycStepStatus overall = KycStepStatus.inProgress,
    VerificationStatus standing = VerificationStatus.pending,
    DateTime? submitted,
  }) => openKyc(
    tester,
    steps,
    overall: overall,
    submitted: submitted,
    overrides: [
      providerKycRepositoryProvider.overrideWith(
        (ref) => kyc = _Kyc(
          ref.watch(mockDatabaseProvider),
          ref.watch(mockBehaviorProvider),
        ),
      ),
    ],
    prepare: (app) {
      final id = app.behavior.currentUserId;
      app.database.users[id] = app.database.users[id]!.copyWith(
        signupRole: UserMode.provider,
        providerVerification: standing,
      );
    },
  );

  VerificationStatus standingOf(TestApp app) =>
      app.database.users[app.behavior.currentUserId]!.providerVerification;

  Future<void> leaveAndComeBack(WidgetTester tester, TestApp app) async {
    await goTo(tester, app, AppRoutes.customerHome);
    await goTo(tester, app, AppRoutes.providerKyc);
  }

  Future<void> sendForm(WidgetTester tester) async {
    await tapOn(tester, kycNext);
    await chooseKind(tester, l10n.idNin);
    await enterInto(tester, l10n.idNumberNin, '12345678901');
    if (idPhoto.evaluate().isNotEmpty) await takePhoto(tester);
    await tapOn(tester, idSend);
    expect(idForm, findsNothing);
  }

  /// Both halves, sent two days ago.
  List<KycStep> sent(KycStepStatus number, KycStepStatus photo) => <KycStep>[
    for (final step in idHalves(number, photo))
      step.copyWith(submittedAt: DateTime.utc(2026, 12, 29)),
  ];

  testWidgets('one tap is all of it, and the home knows without a restart', (
    tester,
  ) async {
    final app = await open(tester, idNotStarted);
    await goTo(tester, app, AppRoutes.customerHome);
    expect(reminder, findsOneWidget);
    await goTo(tester, app, AppRoutes.providerKyc);
    expect(kyc.keys, isEmpty);

    await sendForm(tester);
    expect(kyc.keys, hasLength(1));
    expect(standingOf(app), VerificationStatus.inReview);
    expect(kycOf(app).submittedForReviewAt, isNotNull);
    await goTo(tester, app, AppRoutes.customerHome);
    expect(reminder, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the home knows too when the page was left before the answer', (
    tester,
  ) async {
    final app = await open(tester, idNotStarted);
    await tapOn(tester, kycNext);
    await chooseKind(tester, l10n.idNin);
    await enterInto(tester, l10n.idNumberNin, '12345678901');
    await takePhoto(tester);
    await reveal(tester, idSend);
    app.behavior.latency = const Duration(seconds: 10);
    await tester.tap(idSend);
    await tester.pump();
    app.container.read(routerProvider).go(AppRoutes.customerHome);
    await settle(tester);
    expect(idForm, findsNothing);
    // The picture, the form, and then that it is all.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
    }
    app.behavior.latency = Duration.zero;
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    expect(standingOf(app), VerificationStatus.inReview);
    expect(reminder, findsNothing);
    expect(find.text(l10n.idNotSent), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a hand-over that got lost is made up for when the page opens', (
    tester,
  ) async {
    final app = await open(tester, idNotStarted);
    kyc.cutOff = true;
    await sendForm(tester);
    final tries = kyc.keys.length;
    expect(tries, greaterThan(0));
    expect(kycOf(app).submittedForReviewAt, isNull);
    // The person has done their part, and nothing tells them otherwise.
    expect(
      find.descendant(
        of: idTile,
        matching: find.text(l10n.verificationPending),
      ),
      findsOneWidget,
    );
    expect(find.byType(SButton), findsNothing);
    expect(find.text(l10n.errNetwork), findsNothing);

    kyc.cutOff = false;
    await leaveAndComeBack(tester, app);
    // The same call to the server, not another one.
    expect(kyc.keys, hasLength(tries + 1));
    expect(kyc.keys.toSet(), hasLength(1));
    expect(standingOf(app), VerificationStatus.inReview);
    await leaveAndComeBack(tester, app);
    expect(kyc.keys, hasLength(tries + 1));
    await app.dispose(tester);
  });

  testWidgets('and so is one that never got an answer', (tester) async {
    final app = await open(tester, idNotStarted);
    kyc.hangs = true;
    await sendForm(tester);
    expect(kyc.keys, hasLength(1));
    kyc.hangs = false;
    // Still under way, so it is not made a second time.
    await leaveAndComeBack(tester, app);
    expect(kyc.keys, hasLength(1));

    await tester.pump(const Duration(seconds: 60));
    await settle(tester);
    await leaveAndComeBack(tester, app);
    expect(kyc.keys, hasLength(2));
    expect(kyc.keys.toSet(), hasLength(1));
    expect(standingOf(app), VerificationStatus.inReview);
    await app.dispose(tester);
  });

  testWidgets('what an older version left to a button is handed over', (
    tester,
  ) async {
    final app = await open(
      tester,
      sent(KycStepStatus.inReview, KycStepStatus.inReview),
    );
    expect(kyc.keys, hasLength(1));
    expect(standingOf(app), VerificationStatus.inReview);
    expect(find.byType(SButton), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('refused after a lost hand-over and sent again: that arrives', (
    tester,
  ) async {
    final app = await open(tester, idNotStarted);
    kyc.cutOff = true;
    await sendForm(tester);
    expect(kyc.keys.toSet(), hasLength(1));
    kyc.cutOff = false;
    await tester.pump(const Duration(seconds: 5));
    await app.run(tester, () async {
      kyc.decideStep(
        KycStepKind.governmentId,
        KycStepStatus.rejected,
        reasonKey: 'kycRejectMismatch',
      );
    });
    expect(standingOf(app), VerificationStatus.rejected);
    await leaveAndComeBack(tester, app);

    await sendForm(tester);
    expect(kyc.keys.toSet(), hasLength(2));
    expect(standingOf(app), VerificationStatus.inReview);
    expect(kycOf(app).submittedForReviewAt, isNotNull);
    await app.dispose(tester);
  });

  testWidgets('and so does one that was refused after it was handed over', (
    tester,
  ) async {
    final app = await open(tester, idNotStarted);
    await sendForm(tester);
    final first = kycOf(app).submittedForReviewAt!;
    await tester.pump(const Duration(seconds: 5));
    await app.run(tester, () async {
      kyc.decideStep(
        KycStepKind.idDocumentCapture,
        KycStepStatus.rejected,
        reasonKey: 'kycRejectDocUnreadable',
      );
    });
    await leaveAndComeBack(tester, app);
    await tapOn(tester, kycNext);
    await takePhoto(tester);
    await tapOn(tester, idSend);
    expect(kyc.keys.toSet(), hasLength(2));
    expect(kycOf(app).submittedForReviewAt!.isAfter(first), isTrue);
    expect(standingOf(app), VerificationStatus.inReview);
    await app.dispose(tester);
  });

  testWidgets('a country that asks for the number alone: after its sheet', (
    tester,
  ) async {
    final app = await open(tester, <KycStep>[
      kycStep(KycStepKind.governmentId, KycStepStatus.notStarted),
    ]);
    await tapOn(tester, kycNext);
    await enterInto(tester, l10n.verifyIdNumberLabel, '12345678901');
    // At once, and not when the list has been read again.
    kyc.listTakes = const Duration(minutes: 1);
    await tapOn(tester, kycButton(l10n.verifySubmit));
    expect(find.byType(BottomSheet), findsNothing);
    expect(kyc.keys, hasLength(1));
    expect(standingOf(app), VerificationStatus.inReview);
    await app.dispose(tester);
  });

  group('nobody is handed over', () {
    testWidgets('who is verified', (tester) async {
      final app = await open(
        tester,
        sent(KycStepStatus.verified, KycStepStatus.verified),
        overall: KycStepStatus.verified,
        standing: VerificationStatus.verified,
      );
      await leaveAndComeBack(tester, app);
      expect(kyc.keys, isEmpty);
      await app.dispose(tester);
    });

    testWidgets('who was already', (tester) async {
      final app = await open(
        tester,
        sent(KycStepStatus.inReview, KycStepStatus.inReview),
        submitted: DateTime.utc(2026, 12, 29, 1),
        overall: KycStepStatus.inReview,
        standing: VerificationStatus.inReview,
      );
      await leaveAndComeBack(tester, app);
      expect(kyc.keys, isEmpty);
      await app.dispose(tester);
    });

    testWidgets('while something is missing', (tester) async {
      final app = await open(
        tester,
        sent(KycStepStatus.inProgress, KycStepStatus.notStarted),
      );
      await leaveAndComeBack(tester, app);
      expect(kyc.keys, isEmpty);
      expect(kycNext, findsOneWidget);
      await app.dispose(tester);
    });
  });
}
