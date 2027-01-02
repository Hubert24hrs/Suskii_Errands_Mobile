import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/provider_kyc.dart';
import 'package:suskii_mobile/app/provider_standing.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// The ID on its way over a line that breaks: nothing is lost, nothing is
/// taken for sent that is not, and the page is never locked for good.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late _Line line;
  late _Store store;

  Finder onTile(String text) =>
      find.descendant(of: idTile, matching: find.text(text));

  bool sending(WidgetTester tester) => tester.widget<SButton>(idSend).loading;

  /// The page of the documents, over a line and a store that a test breaks.
  Future<TestApp> opened(
    WidgetTester tester, {
    required List<KycStep> steps,
    KycStepStatus overall = KycStepStatus.inProgress,
    bool quiet = false,
  }) async {
    final app = await openKyc(
      tester,
      steps,
      overall: overall,
      overrides: <Override>[
        providerKycRepositoryProvider.overrideWith(
          (ref) => line = _Line(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            quiet: quiet,
          ),
        ),
        mediaUploadRepositoryProvider.overrideWith(
          (ref) => store = _Store(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    // Made when it is asked for the first time.
    app.container.read(mediaUploadRepositoryProvider);
    return app;
  }

  /// Opens the form of somebody who has sent nothing yet, and fills it in.
  Future<void> fill(WidgetTester tester, {required String number}) async {
    await tapOn(tester, kycNext);
    await chooseKind(tester, l10n.idNin);
    await enterInto(tester, l10n.idNumberNin, number);
    await takePhoto(tester);
    await reveal(tester, idSend);
  }

  /// The form with everything in it, a tap away from being sent.
  Future<TestApp> filled(WidgetTester tester, {bool quiet = false}) async {
    final app = await opened(tester, steps: idNotStarted, quiet: quiet);
    await fill(tester, number: '12345678901');
    return app;
  }

  /// The same for a photo that was refused, whose number waits.
  Future<TestApp> filledWithPhoto(WidgetTester tester) async {
    final app = await opened(
      tester,
      steps: idHalves(
        KycStepStatus.inReview,
        KycStepStatus.rejected,
        photoReason: 'kycRejectDocUnreadable',
      ),
      overall: KycStepStatus.rejected,
    );
    await tapOn(tester, kycNext);
    await takePhoto(tester);
    await reveal(tester, idSend);
    return app;
  }

  /// The number alone, for a photo that stays.
  Future<void> sendNumber(WidgetTester tester, String number) async {
    await tapOn(tester, kycNext);
    await chooseKind(tester, l10n.idNin);
    await enterInto(tester, l10n.idNumberNin, number);
    expect(idPhoto, findsNothing);
    await tapOn(tester, idSend);
  }

  Future<void> refuseNumber(WidgetTester tester) async {
    line.decideStep(
      KycStepKind.governmentId,
      KycStepStatus.rejected,
      reasonKey: 'kycRejectMismatch',
    );
    await settle(tester);
  }

  Future<void> goBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(idForm, findsNothing);
  }

  /// What was held up on the line gets there now. Answers what the server
  /// says to it, or null when it takes it.
  Future<String?> arriveNow(WidgetTester tester, TestApp app) =>
      app.run(tester, () async {
        try {
          await line.late.removeAt(0)();
          return null;
        } on AppError catch (error) {
          return error.code;
        }
      });

  String? numberOnFile(TestApp app) =>
      app.database.identityDocuments[app.behavior.currentUserId]?.number;

  String? photoOnFile(TestApp app) =>
      app.database.idPhotoFiles[app.behavior.currentUserId];

  group('the picture', () {
    testWidgets('that does not end: the form is free again, and what gets '
        'there late is the one that counts', (tester) async {
      final app = await filled(tester);
      store.waits = true;
      await tester.tap(idSend);
      await tester.pump(const Duration(seconds: 119));
      expect(find.text(l10n.idUploading), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(sending(tester), isFalse);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(idPicture, findsOneWidget);
      expect(line.keys, isEmpty);

      await reveal(tester, idSend);
      await tester.tap(idSend);
      await tester.pump();
      expect(store.uploads, hasLength(2));
      store.uploads.first.complete();
      await settle(tester);
      expect(idForm, findsNothing);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      final photo = photoOnFile(app);
      expect(photo, isNotNull);

      // The second one gets there too, and nobody waits for it any more.
      store.uploads.last.complete();
      await settle(tester);
      expect(photoOnFile(app), photo);
      expect(line.keys, hasLength(1));
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });

    testWidgets('that got there between two tries does not go up again', (
      tester,
    ) async {
      final app = await filled(tester);
      store.waits = true;
      await tester.tap(idSend);
      await tester.pump(const Duration(minutes: 2));
      await settle(tester);
      expect(sending(tester), isFalse);
      store.uploads.single.complete();
      await settle(tester);

      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(store.uploads, hasLength(1));
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });
  });

  group('the form', () {
    testWidgets('whose answer never comes is asked about once more, with the '
        'same key', (tester) async {
      final app = await filled(tester);
      line.next.add(_Fate.hangsAfterArriving);
      await tester.tap(idSend);
      await tester.pump();
      await tester.pump(const Duration(seconds: 59));
      expect(find.text(l10n.idSending), findsOneWidget);
      expect(line.keys, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(idForm, findsNothing);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      expect(line.keys, hasLength(2));
      expect(line.keys.toSet(), hasLength(1));
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });

    testWidgets('is free again when that does not help either', (tester) async {
      final app = await filled(tester);
      line.next.addAll(<_Fate>[_Fate.hangsAfterArriving, _Fate.hangs]);
      await tester.tap(idSend);
      await tester.pump();
      await tester.pump(const Duration(seconds: 60));
      await tester.pump(const Duration(seconds: 29));
      expect(sending(tester), isTrue);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(sending(tester), isFalse);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(idPicture, findsOneWidget);

      // The same form is the same form, however often it is sent.
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(line.keys.toSet(), hasLength(1));
      expect(formsTaken(app), 1);
      expect(store.uploads, hasLength(1));
      await app.dispose(tester);
    });

    testWidgets('with a number put right after a lost answer: that number '
        'arrives', (tester) async {
      final app = await filled(tester);
      line.next.addAll(<_Fate>[_Fate.answerLost, _Fate.lost]);
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(numberOnFile(app), '12345678901');

      await enterInto(tester, l10n.idNumberNin, '12345678902');
      line.next.add(_Fate.lost);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      // The server had an ID from this person, and not this one.
      expect(numberOnFile(app), '12345678902');
      expect(line.keys.toSet(), hasLength(2));
      await app.dispose(tester);
    });

    testWidgets('with a picture taken again after a lost answer: that picture '
        'arrives', (tester) async {
      final app = await filledWithPhoto(tester);
      line.next.addAll(<_Fate>[_Fate.answerLost, _Fate.lost]);
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      final first = photoOnFile(app);
      expect(app.database.uploadedObjects[first], FakePicker.lengthOf(1));

      await takePhoto(tester);
      line.next.add(_Fate.lost);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(
        app.database.uploadedObjects[photoOnFile(app)],
        FakePicker.lengthOf(2),
      );
      await app.dispose(tester);
    });

    for (final bool left in <bool>[false, true]) {
      testWidgets('that arrives after the one put right is turned away'
          '${left ? ', also when the form was left in between' : ''}', (
        tester,
      ) async {
        final app = await filled(tester);
        line.next.addAll(<_Fate>[_Fate.late, _Fate.lost]);
        await tapOn(tester, idSend);
        expect(find.text(l10n.errNetwork), findsOneWidget);
        if (left) {
          await goBack(tester);
          await fill(tester, number: '12345678902');
        } else {
          await enterInto(tester, l10n.idNumberNin, '12345678902');
        }
        await tapOn(tester, idSend);
        expect(idForm, findsNothing);
        expect(onTile(l10n.verificationPending), findsOneWidget);
        expect(numberOnFile(app), '12345678902');

        expect(await arriveNow(tester, app), ErrorCodes.idempotencyKeyReused);
        expect(numberOnFile(app), '12345678902');
        expect(formsTaken(app), 1);
        expect(line.keys, hasLength(3));
        expect(line.keys.toSet(), hasLength(1));
        await app.dispose(tester);
      });
    }

    testWidgets('that arrives after one from a form opened much later is '
        'turned away', (tester) async {
      final app = await filled(tester);
      // The first gets there in silence. The second finds that out, and then
      // the line breaks again.
      line.next.addAll(<_Fate?>[_Fate.answerLost, _Fate.lost]);
      await tapOn(tester, idSend);
      line.next.addAll(<_Fate?>[null, _Fate.late, _Fate.lost]);
      await enterInto(tester, l10n.idNumberNin, '12345678902');
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(numberOnFile(app), '12345678901');
      await goBack(tester);

      await refuseNumber(tester);
      await sendNumber(tester, '12345678903');
      expect(idForm, findsNothing);
      expect(await arriveNow(tester, app), ErrorCodes.idempotencyKeyReused);
      expect(numberOnFile(app), '12345678903');
      expect(onTile(l10n.verificationPending), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('with a picture that arrives after the one taken again is '
        'turned away', (tester) async {
      final app = await filledWithPhoto(tester);
      line.next.addAll(<_Fate>[_Fate.late, _Fate.lost]);
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final second = photoOnFile(app);
      expect(app.database.uploadedObjects[second], FakePicker.lengthOf(2));

      expect(await arriveNow(tester, app), ErrorCodes.idempotencyKeyReused);
      expect(photoOnFile(app), second);
      expect(line.keys.toSet(), hasLength(1));
      await app.dispose(tester);
    });

    testWidgets('that is refused after the one before got there: the list '
        'says what is on file', (tester) async {
      final app = await filled(tester, quiet: true);
      line.next.addAll(<_Fate>[_Fate.answerLost, _Fate.lost]);
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      // The number of somebody else.
      await enterInto(tester, l10n.idNumberNin, '22222222222');
      await tapOn(tester, idSend);
      expect(find.text(l10n.errIdentityAlreadyRegistered), findsOneWidget);
      expect(numberOnFile(app), '12345678901');

      await goBack(tester);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      expect(kycNext, findsNothing);
      // Nobody else would tell the server that this is all.
      expect(kycOf(app).submittedForReviewAt, isNotNull);
      await app.dispose(tester);
    });

    testWidgets('that got there in silence and was refused, sent again as it '
        'is: an officer gets it again', (tester) async {
      final app = await opened(
        tester,
        steps: idHalves(
          KycStepStatus.rejected,
          KycStepStatus.inReview,
          numberReason: 'kycRejectMismatch',
        ),
        overall: KycStepStatus.rejected,
      );
      line.next.addAll(<_Fate>[_Fate.answerLost, _Fate.lost]);
      await sendNumber(tester, '12345678901');
      expect(find.text(l10n.errNetwork), findsOneWidget);
      await goBack(tester);
      expect(onTile(l10n.verificationPending), findsOneWidget);

      await refuseNumber(tester);
      await sendNumber(tester, '12345678901');
      expect(idForm, findsNothing);
      expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      expect(formsTaken(app), 2);
      await app.dispose(tester);
    });

    testWidgets('does not stop for news about the person', (tester) async {
      final app = await filled(tester);
      line.next.add(_Fate.hangsAfterArriving);
      await tester.tap(idSend);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Something older was refused, and the app reads the account again.
      setStanding(app, VerificationStatus.rejected);
      await app.run(
        tester,
        () => app.container.read(providerStandingProvider).refresh(),
      );
      expect(
        app.container.read(authStateProvider).value!.user!.providerVerification,
        VerificationStatus.rejected,
      );
      expect(app.container.read(idTripProvider), IdTrip.sending);
      expect(sending(tester), isTrue);

      line.waiting.single.complete(kycOf(app));
      await settle(tester);
      expect(idForm, findsNothing);
      expect(onTile(l10n.verificationPending), findsOneWidget);
      expect(line.keys, hasLength(1));
      await app.dispose(tester);
    });
  });

  group('signed out while it is on its way', () {
    /// Signs out and in again as [person], who has sent nothing yet, and
    /// opens the page of the documents.
    Future<void> passOn(WidgetTester tester, TestApp app, String person) async {
      await app.run(
        tester,
        () => app.container.read(authRepositoryProvider).signOut(),
      );
      expect(app.container.read(idTripProvider), isNull);
      app.behavior.currentUserId = person;
      app.database.kycProfiles[person] = ProviderKycProfile(
        userId: person,
        kind: ProviderKind.individual,
        serviceCategoryIds: const <String>[],
        serviceAreaIds: const <String>[],
        steps: idNotStarted,
        overallStatus: KycStepStatus.inProgress,
      );
      await signInThroughUi(tester);
      await goTo(tester, app, AppRoutes.providerKyc);
    }

    for (final (String who, String person, bool arrives)
        in <(String, String, bool)>[
          ('the next person', 'user-chidi', true),
          ('the next person, when it failed', 'user-chidi', false),
          ('the same person again', 'user-ada', false),
        ]) {
      testWidgets('$who finds the page free and hears nothing of it', (
        tester,
      ) async {
        final app = await filled(tester);
        line.next.add(_Fate.hangs);
        await tester.tap(idSend);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(app.container.read(idTripProvider), IdTrip.sending);
        final before = kycOf(app);

        await passOn(tester, app, person);
        expect(tester.widget<SButton>(kycNext).loading, isFalse);
        await tapOn(tester, kycNext);
        expect(idForm, findsOneWidget);

        if (arrives) {
          line.waiting.single.complete(
            before.copyWith(
              steps: idHalves(KycStepStatus.inReview, KycStepStatus.inReview),
            ),
          );
        } else {
          line.waiting.single.completeError(const AppError(ErrorCodes.network));
        }
        await settle(tester);
        // Looked for at once: a toast goes away by itself.
        expect(find.text(l10n.idNotSent), findsNothing);
        await tester.pump(const Duration(minutes: 2));
        await settle(tester);
        // Not made again in the name of whoever is signed in now.
        expect(line.keys, hasLength(1));
        expect(idForm, findsOneWidget);
        expect(kycOf(app).steps, idNotStarted);
        expect(kycOf(app).submittedForReviewAt, isNull);
        await app.dispose(tester);
      });
    }

    testWidgets('the picture gets there and is not sent for the next person', (
      tester,
    ) async {
      final app = await filled(tester);
      store.waits = true;
      await tester.tap(idSend);
      await tester.pump();
      expect(app.container.read(idTripProvider), IdTrip.uploading);
      await passOn(tester, app, 'user-chidi');
      store.uploads.single.complete();
      await settle(tester);
      expect(line.keys, isEmpty);
      expect(formsTaken(app), 0);
      expect(numberOnFile(app), isNull);
      expect(find.text(l10n.idNotSent), findsNothing);
      await app.dispose(tester);
    });
  });
}

/// What a bad line does to one call.
enum _Fate {
  /// It does not get there, and the app hears so at once.
  lost,

  /// It gets there, and its answer gets lost.
  answerLost,

  /// It does not get there, and the app hears nothing at all.
  hangs,

  /// It gets there, and the app hears nothing at all.
  hangsAfterArriving,

  /// The app hears at once that there is no connection, and it gets there
  /// when the test says so.
  late,
}

/// The server behind a line that a test breaks, call by call.
class _Line extends MockProviderKycRepository {
  _Line(super.db, super.behavior, {this.quiet = false});

  /// The list hears nothing by itself, as with the server.
  final bool quiet;

  /// What happens to the next calls, null for one on a good line. After those
  /// the line is good again.
  final List<_Fate?> next = <_Fate?>[];

  /// The key of every call that sent an ID, in turn.
  final List<String> keys = <String>[];

  /// What the app is still waiting for.
  final List<Completer<ProviderKycProfile>> waiting =
      <Completer<ProviderKycProfile>>[];

  /// What has not got there yet.
  final List<Future<ProviderKycProfile> Function()> late =
      <Future<ProviderKycProfile> Function()>[];

  Future<ProviderKycProfile> _over(
    String key,
    Future<ProviderKycProfile> Function() call,
  ) async {
    keys.add(key);
    final fate = next.isEmpty ? null : next.removeAt(0);
    if (fate == _Fate.late) late.add(call);
    if (fate == _Fate.lost || fate == _Fate.late) {
      throw const AppError(ErrorCodes.network);
    }
    if (fate != _Fate.hangs) {
      final answer = await call();
      if (fate == null) return answer;
      if (fate == _Fate.answerLost) throw const AppError(ErrorCodes.network);
    }
    final never = Completer<ProviderKycProfile>();
    waiting.add(never);
    return never.future;
  }

  @override
  Stream<ProviderKycProfile> watchKycProfile() => quiet
      ? Stream<ProviderKycProfile>.fromFuture(getKycProfile())
      : super.watchKycProfile();

  @override
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  }) => _over(
    idempotencyKey,
    () => super.submitIdentity(input, idempotencyKey: idempotencyKey),
  );

  @override
  Future<ProviderKycProfile> submitStep(
    KycStepKind kind,
    Object input, {
    required String idempotencyKey,
  }) => _over(
    idempotencyKey,
    () => super.submitStep(kind, input, idempotencyKey: idempotencyKey),
  );
}

/// A store where pictures arrive when the test says so.
class _Store extends MockMediaUploadRepository {
  _Store(super.db, super.behavior);

  bool waits = false;
  final List<Completer<void>> uploads = <Completer<void>>[];

  @override
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  }) async {
    final arrives = Completer<void>();
    uploads.add(arrives);
    if (waits) await arrives.future;
    return super.upload(
      bucket: bucket,
      bytes: bytes,
      contentType: contentType,
      requestId: requestId,
      objectName: objectName,
    );
  }
}
