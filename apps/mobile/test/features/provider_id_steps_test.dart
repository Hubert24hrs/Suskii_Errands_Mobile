import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/provider_kyc.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/provider/provider_feed_page.dart';
import 'package:suskii_mobile/features/provider/provider_id_form.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// The page of the documents. 2026-12-30: a provider typed the number of
/// their ID, read that it was in review and left. Nobody can check a number
/// without the photo, so an ID is one thing here and says what is missing.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final work = find.byKey(const ValueKey<String>('kyc.work'));

  Finder onTile(String text) =>
      find.descendant(of: idTile, matching: find.text(text));

  Future<void> fillForm(WidgetTester tester) async {
    await chooseKind(tester, l10n.idNin);
    await enterInto(tester, l10n.idNumberNin, '12345678901');
    await takePhoto(tester);
  }

  group('how far the ID is, in the same few words everywhere', () {
    const none = KycStepStatus.notStarted;
    const incomplete = KycStepStatus.inProgress;
    const waiting = KycStepStatus.inReview;
    const approved = KycStepStatus.verified;
    const refused = KycStepStatus.rejected;
    const expired = KycStepStatus.expired;
    for (final (
          KycStepStatus number,
          KycStepStatus photo,
          String word,
          String says,
          String? button,
        )
        in <(KycStepStatus, KycStepStatus, String, String, String?)>[
          (
            none,
            none,
            l10n.kycStatusNotStarted,
            l10n.idNotStartedBody,
            l10n.idActionStart,
          ),
          (
            incomplete,
            none,
            l10n.idPhotoMissing,
            l10n.idPhotoMissingBody,
            l10n.idActionPhoto,
          ),
          (
            none,
            waiting,
            l10n.idNumberMissing,
            l10n.idNumberMissingBody,
            l10n.idActionNumber,
          ),
          (
            waiting,
            waiting,
            l10n.verificationPending,
            l10n.idWaitingBody,
            null,
          ),
          // An officer decides the halves one by one. One of them alone is
          // no answer yet.
          (
            approved,
            waiting,
            l10n.verificationPending,
            l10n.idWaitingBody,
            null,
          ),
          (
            refused,
            waiting,
            l10n.verificationRejected,
            l10n.kycRejectMismatch,
            l10n.idActionAgain,
          ),
          (
            waiting,
            refused,
            l10n.verificationRejected,
            l10n.kycRejectDocUnreadable,
            l10n.idActionAgain,
          ),
          (
            refused,
            refused,
            l10n.verificationRejected,
            '${l10n.kycRejectMismatch}\n${l10n.kycRejectDocUnreadable}',
            l10n.idActionAgain,
          ),
          (
            approved,
            approved,
            l10n.verificationVerified,
            l10n.idVerifiedBody,
            null,
          ),
          (
            expired,
            approved,
            l10n.verificationExpired,
            l10n.idExpiredBody,
            l10n.idActionAgain,
          ),
        ]) {
      testWidgets('number ${number.name}, photo ${photo.name}: $word', (
        tester,
      ) async {
        final app = await openKyc(
          tester,
          idHalves(
            number,
            photo,
            numberReason: number == refused ? 'kycRejectMismatch' : null,
            photoReason: photo == refused ? 'kycRejectDocUnreadable' : null,
          ),
          submitted: DateTime.utc(2100),
        );
        expect(find.text(l10n.idTitle), findsOneWidget);
        expect(onTile(word), findsOneWidget);
        expect(onTile(says), findsOneWidget);
        expect(find.text(l10n.kycStepGovernmentId), findsNothing);
        expect(find.text(l10n.kycStepIdDocumentCapture), findsNothing);
        if (button == null) {
          expect(kycNext, findsNothing);
        } else {
          expect(tester.widget<SButton>(kycNext).label, button);
        }
        await app.dispose(tester);
      });
    }

    for (final String? reason in <String?>[
      'kycRejectOther',
      'kycRejectSomethingNew',
      null,
    ]) {
      testWidgets('another reason, or one this version does not know, is '
          'about the ID ($reason)', (tester) async {
        final app = await openKyc(
          tester,
          idHalves(
            KycStepStatus.rejected,
            KycStepStatus.rejected,
            numberReason: reason,
            photoReason: reason,
          ),
          overall: KycStepStatus.rejected,
        );
        // Once, and not as a "step", which the person was never shown.
        expect(onTile(l10n.idNotApproved), findsOneWidget);
        expect(find.text(l10n.kycRejectOther), findsNothing);
        await app.dispose(tester);
      });
    }
  });

  testWidgets('a country that asks for one half keeps the tile it had', (
    tester,
  ) async {
    final app = await openKyc(tester, <KycStep>[
      kycStep(KycStepKind.governmentId, KycStepStatus.notStarted),
      kycStep(
        KycStepKind.idDocumentCapture,
        KycStepStatus.notStarted,
        isRequired: false,
      ),
    ]);
    expect(idTile, findsNothing);
    expect(find.text(l10n.kycStepGovernmentId), findsOneWidget);
    expect(find.text(l10n.kycStepIdDocumentCapture), findsOneWidget);
    await tapOn(tester, kycNext);
    expect(find.byType(ProviderIdForm), findsNothing);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(l10n.kycStepGovernmentIdBody),
      ),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('everything else the country asks for keeps a place of its own', (
    tester,
  ) async {
    final app = await openKyc(tester, <KycStep>[
      kycStep(KycStepKind.idDocumentCapture, KycStepStatus.notStarted),
      kycStep(KycStepKind.policeClearance, KycStepStatus.notStarted),
      kycStep(KycStepKind.governmentId, KycStepStatus.notStarted),
      kycStep(KycStepKind.guarantor, KycStepStatus.inReview),
    ]);
    expect(idTile, findsOneWidget);
    // Where the first half of it stands in the list.
    expect(
      tester.getTopLeft(idTile).dy,
      lessThan(tester.getTopLeft(find.text(l10n.kycStepPoliceClearance)).dy),
    );
    expect(find.text(l10n.kycWaitingBody), findsOneWidget);
    expect(tester.widget<SButton>(kycNext).label, l10n.idActionStart);

    // The next thing that is missing opens by itself.
    await tapOn(tester, idTile);
    await fillForm(tester);
    await tapOn(tester, idSend);
    expect(idForm, findsNothing);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(l10n.kycStepPoliceClearanceBody),
      ),
      findsOneWidget,
    );
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await settle(tester);
    expect(
      tester.widget<SButton>(kycNext).label,
      l10n.kycNextStep(l10n.kycStepPoliceClearance),
    );
    // Not all of it is there, so nobody was told that it is.
    expect(kycOf(app).submittedForReviewAt, isNull);
    await app.dispose(tester);
  });

  testWidgets('one form, one tap, and it waits for somebody at Suskii', (
    tester,
  ) async {
    final app = await openKyc(tester, idNotStarted);
    await tapOn(tester, kycNext);
    await fillForm(tester);
    await tapOn(tester, idSend);
    expect(idForm, findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(onTile(l10n.verificationPending), findsOneWidget);
    expect(onTile(l10n.idWaitingBody), findsOneWidget);
    expect(find.byType(SButton), findsNothing);
    expect(kycOf(app).submittedForReviewAt, isNotNull);
    // Nothing to open while it waits.
    await tapOn(tester, idTile);
    expect(idForm, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('on a slow connection the answer shows at once, and nothing is '
      'asked for twice', (tester) async {
    final app = await openKyc(
      tester,
      idNotStarted,
      overrides: [
        providerKycRepositoryProvider.overrideWith(
          (ref) => _SlowList(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    Future<void> listArrives() async {
      await tester.pump(_SlowList.takes);
      await settle(tester);
    }

    await listArrives();
    await tapOn(tester, kycNext);
    await fillForm(tester);
    await tapOn(tester, idSend);
    expect(onTile(l10n.verificationPending), findsOneWidget);
    expect(kycNext, findsNothing);
    await listArrives();
    expect(onTile(l10n.verificationPending), findsOneWidget);
    expect(kycNext, findsNothing);
    expect(formsTaken(app), 1);
    await app.dispose(tester);
  });

  testWidgets('what the country does not ask for holds nobody up', (
    tester,
  ) async {
    final app = await openKyc(tester, submitted: DateTime.utc(2100), <KycStep>[
      ...idHalves(KycStepStatus.inReview, KycStepStatus.inReview),
      kycStep(
        KycStepKind.policeClearance,
        KycStepStatus.expired,
        isRequired: false,
      ),
    ]);
    expect(kycNext, findsNothing);
    expect(find.text(l10n.kycStepPoliceClearance), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('an answer of staff shows while the page is open', (
    tester,
  ) async {
    final app = await openKyc(
      tester,
      idHalves(KycStepStatus.inReview, KycStepStatus.inReview),
      submitted: DateTime.utc(2100),
      // As the real server: it is asked now and then, and pushes nothing.
      overrides: [
        providerKycRepositoryProvider.overrideWith(
          (ref) => _AskedOnly(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
      prepare: (app) => setStanding(app, VerificationStatus.inReview),
    );
    expect(onTile(l10n.verificationPending), findsOneWidget);
    final id = app.behavior.currentUserId;
    app.database.kycProfiles[id] = kycOf(app).copyWith(
      overallStatus: KycStepStatus.rejected,
      steps: idHalves(
        KycStepStatus.inReview,
        KycStepStatus.rejected,
        photoReason: 'kycRejectDocUnreadable',
      ),
    );
    app.database.notificationEvents.add(
      AppNotification(
        id: 'n-1',
        kind: 'system',
        title: '',
        body: '',
        read: false,
        createdAt: DateTime.utc(2026, 12, 31),
        deeplink: '/verify',
      ),
    );
    await settle(tester);
    expect(onTile(l10n.verificationRejected), findsOneWidget);
    expect(onTile(l10n.kycRejectDocUnreadable), findsOneWidget);
    expect(tester.widget<SButton>(kycNext).label, l10n.idActionAgain);
    await app.dispose(tester);
  });

  testWidgets('an approval that was taken back is known to the whole app once '
      'this page has read it', (tester) async {
    final app = await openKyc(
      tester,
      idHalves(
        KycStepStatus.rejected,
        KycStepStatus.verified,
        numberReason: 'kycRejectMismatch',
      ),
      overall: KycStepStatus.rejected,
      prepare: (app) => setStanding(app, VerificationStatus.verified),
    );
    VerificationStatus known() =>
        app.container.read(authStateProvider).value!.user!.providerVerification;
    // The list and the account do not agree yet, and the app asked about it.
    expect(known(), VerificationStatus.verified);
    setStanding(app, VerificationStatus.rejected);
    await goTo(tester, app, AppRoutes.customerHome);
    await goTo(tester, app, AppRoutes.providerKyc);
    expect(known(), VerificationStatus.rejected);
    await goTo(tester, app, AppRoutes.customerProfile);
    expect(statusOnProfile(l10n.verificationRejected), findsOneWidget);
    await app.dispose(tester);
  });

  group('a weak connection', () {
    Future<(TestApp, _Spoken)> listening(WidgetTester tester) async {
      late _Spoken list;
      final app = await openKyc(
        tester,
        idHalves(KycStepStatus.inReview, KycStepStatus.inReview),
        submitted: DateTime.utc(2100),
        overrides: [
          providerKycRepositoryProvider.overrideWith(
            (ref) => list = _Spoken(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      return (app, list);
    }

    testWidgets('a reading that fails later takes nothing off the page', (
      tester,
    ) async {
      final (app, list) = await listening(tester);
      list.says.add(kycOf(app));
      await settle(tester);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      // The app asks again by itself for some 40 seconds, and then gives up.
      list
        ..down = true
        ..says.addError(const AppError(ErrorCodes.network));
      for (var second = 1; second <= 60; second++) {
        await tester.pump(const Duration(seconds: 1));
        expect(
          onTile(l10n.verificationPending),
          findsOneWidget,
          reason: 'after $second seconds',
        );
      }
      final read = app.container.read(providerKycProfileProvider);
      expect(read.isLoading, isFalse, reason: 'it has given up');
      expect(read.hasError, isTrue);
      // The list itself goes on, and what it says next is there at once.
      list.says.add(
        kycOf(app).copyWith(
          steps: idHalves(KycStepStatus.verified, KycStepStatus.verified),
          overallStatus: KycStepStatus.verified,
        ),
      );
      await settle(tester);
      expect(onTile(l10n.verificationVerified), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('where nothing was ever read it says so, and offers to retry', (
      tester,
    ) async {
      final (app, list) = await listening(tester);
      list
        ..down = true
        ..says.addError(const AppError(ErrorCodes.network));
      // While the app asks again by itself this page waits, as every page.
      await tester.pump(const Duration(seconds: 5));
      expect(find.byType(SSkeletonListTile), findsWidgets);
      expect(find.text(l10n.stateErrorGeneric), findsNothing);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text(l10n.stateErrorGeneric), findsOneWidget);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      list.down = false;
      await tester.tap(find.text(l10n.actionRetry));
      await settle(tester);
      list.says.add(kycOf(app));
      await settle(tester);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      await app.dispose(tester);
    });
  });

  testWidgets('verified: one button, and it leads to the errands', (
    tester,
  ) async {
    // The approval came while the app was open, which still holds the
    // standing from before it.
    final app = await openKyc(
      tester,
      idHalves(KycStepStatus.verified, KycStepStatus.verified),
      overall: KycStepStatus.verified,
      prepare: (app) => setStanding(app, VerificationStatus.inReview),
    );
    expect(onTile(l10n.verificationVerified), findsOneWidget);
    expect(find.text(l10n.kycChecklistIntro), findsNothing);
    expect(kycNext, findsNothing);
    setStanding(app, VerificationStatus.verified);
    expect(
      app.container.read(bootstrapProvider).value!.user!.providerVerification,
      VerificationStatus.inReview,
    );
    expect(app.container.read(modeControllerProvider), UserMode.customer);

    expect(tester.widget<SButton>(work).label, l10n.idActionWork);
    await tapOn(tester, work);
    expect(app.container.read(modeControllerProvider), UserMode.provider);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.providerFeed,
    );
    expect(find.byType(ProviderFeedPage), findsOneWidget);
    // And now it knows, for Profile and everything else that goes by it.
    expect(
      app.container.read(bootstrapProvider).value!.user!.providerVerification,
      VerificationStatus.verified,
    );
    await app.dispose(tester);
  });

  testWidgets('without a connection the way to the errands says so', (
    tester,
  ) async {
    final app = await openKyc(
      tester,
      idHalves(KycStepStatus.verified, KycStepStatus.verified),
      overall: KycStepStatus.verified,
    );
    app.behavior.offline = true;
    await tapOn(tester, work);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(tester.widget<SButton>(work).loading, isFalse);
    expect(app.container.read(modeControllerProvider), UserMode.customer);
    app.behavior.offline = false;
    await app.dispose(tester);
  });

  testWidgets('on the sign up path it can wait, and later it is done', (
    tester,
  ) async {
    final app = await openKyc(tester, idNotStarted, firstRun: true);
    final skip = find.byKey(const ValueKey<String>('kyc.skip'));
    expect(find.text(l10n.providerDocsIntro), findsOneWidget);
    expect(tester.widget<SButton>(skip).label, l10n.providerSkipForNow);
    await tapOn(tester, kycNext);
    await fillForm(tester);
    await tapOn(tester, idSend);
    // It asked for what has been done now.
    expect(find.text(l10n.providerDocsIntro), findsNothing);
    expect(tester.widget<SButton>(skip).label, l10n.actionContinue);
    await tapOn(tester, skip);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.customerHome,
    );
    await app.dispose(tester);
  });

  testWidgets('on the sign up path nothing asks for an ID that is on its way', (
    tester,
  ) async {
    final app = await openKyc(tester, idNotStarted, firstRun: true);
    final skip = find.byKey(const ValueKey<String>('kyc.skip'));
    await tapOn(tester, kycNext);
    await fillForm(tester);
    await reveal(tester, idSend);
    app.behavior.latency = const Duration(seconds: 10);
    await tester.tap(idSend);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(idForm, findsNothing);
    expect(onTile(l10n.idUploading), findsOneWidget);
    expect(find.text(l10n.providerDocsIntro), findsNothing);
    expect(tester.widget<SButton>(skip).label, l10n.actionContinue);

    // It did not get there, so all of it is still to be done.
    app.behavior.offline = true;
    await tester.pump(const Duration(seconds: 10));
    await settle(tester);
    expect(find.text(l10n.providerDocsIntro), findsOneWidget);
    expect(tester.widget<SButton>(skip).label, l10n.providerSkipForNow);
    await app.dispose(tester);
  });

  group('small screens and large text', () {
    for (final (Size size, double scale, ThemeMode theme)
        in <(Size, double, ThemeMode)>[
          (const Size(320, 640), 2, ThemeMode.light),
          (const Size(390, 844), 2, ThemeMode.dark),
          (const Size(320, 640), 1, ThemeMode.dark),
        ]) {
      testWidgets(
        '${size.width.round()} points, text at ${(scale * 100).round()} percent, '
        '${theme.name}',
        (tester) async {
          final app = await openKyc(
            tester,
            <KycStep>[
              ...idHalves(
                KycStepStatus.rejected,
                KycStepStatus.rejected,
                numberReason: 'kycRejectMismatch',
                photoReason: 'kycRejectDocUnreadable',
              ),
              kycStep(KycStepKind.policeClearance, KycStepStatus.inReview),
            ],
            overall: KycStepStatus.rejected,
            firstRun: true,
            size: size,
            textScale: scale,
            themeMode: theme,
          );
          await reveal(tester, idTile);
          // The state stays readable beside a long name, or below it.
          final word = tester.getRect(onTile(l10n.verificationRejected));
          expect(word.left, greaterThanOrEqualTo(0));
          expect(word.right, lessThanOrEqualTo(size.width));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await reveal(tester, kycNext);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await app.dispose(tester);
        },
      );
    }
  });
}

/// The server's list: each look at it takes a while.
class _SlowList extends MockProviderKycRepository {
  _SlowList(super.db, super.behavior);

  static const Duration takes = Duration(seconds: 30);

  @override
  Stream<ProviderKycProfile> watchKycProfile() async* {
    await Future<void>.delayed(takes);
    yield await getKycProfile();
  }
}

/// A list that says what the test says, when the test says it. Where the line
/// is [down], the first reading of whoever starts to listen fails.
class _Spoken extends MockProviderKycRepository {
  _Spoken(super.db, super.behavior);

  final StreamController<ProviderKycProfile> says =
      StreamController<ProviderKycProfile>.broadcast();
  bool down = false;

  @override
  Stream<ProviderKycProfile> watchKycProfile() async* {
    if (down) {
      yield* Stream<ProviderKycProfile>.error(
        const AppError(ErrorCodes.network),
      );
    }
    yield* says.stream;
  }
}

/// Tells what stands there when it is asked, and nothing by itself.
class _AskedOnly extends MockProviderKycRepository {
  _AskedOnly(super.db, super.behavior);

  @override
  Stream<ProviderKycProfile> watchKycProfile() async* {
    yield await getKycProfile();
  }
}
