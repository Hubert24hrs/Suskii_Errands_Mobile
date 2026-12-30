import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// 2026-12-30: a provider typed the number of their ID, read that it was in
/// review and left. Nobody can check a number without the photo, and the page
/// had only said "Complete all required steps" for a few seconds.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder button(String label) =>
      find.byWidgetPredicate((w) => w is SButton && w.label == label);
  final nextNumber = button(l10n.kycNextStep(l10n.kycStepGovernmentId));
  final nextPhoto = button(l10n.kycNextStep(l10n.kycStepIdDocumentCapture));
  final submit = button(l10n.kycSubmitForReview);
  final photoSheet = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.text(l10n.kycStepIdDocumentCaptureBody),
  );

  KycStep step(
    KycStepKind kind,
    KycStepStatus status, {
    bool isRequired = true,
  }) => KycStep(
    kind: kind,
    status: status,
    attemptCount: 0,
    isRequired: isRequired,
  );

  /// The page of somebody whose country asks for an ID and nothing else.
  Future<TestApp> open(
    WidgetTester tester,
    List<KycStep> steps, {
    DateTime? submitted,
    bool slowly = false,
  }) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _Picker();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final app = await TestApp.pump(
      tester,
      overrides: [
        if (slowly)
          providerKycRepositoryProvider.overrideWith(
            (ref) => _SlowList(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
      ],
    );
    await signInThroughUi(tester);
    final id = app.behavior.currentUserId;
    app.database.kycProfiles[id] = ProviderKycProfile(
      userId: id,
      kind: ProviderKind.individual,
      serviceCategoryIds: const <String>[],
      serviceAreaIds: const <String>[],
      steps: steps,
      overallStatus: KycStepStatus.inProgress,
      submittedForReviewAt: submitted,
    );
    await goTo(tester, app, AppRoutes.providerKyc);
    return app;
  }

  testWidgets('the number leads to the photo, and only then to the review', (
    tester,
  ) async {
    final app = await open(tester, <KycStep>[
      step(KycStepKind.governmentId, KycStepStatus.notStarted),
      step(KycStepKind.idDocumentCapture, KycStepStatus.notStarted),
    ]);
    expect(submit, findsNothing);
    await tapOn(tester, nextNumber);
    await enterInto(tester, l10n.verifyIdNumberLabel, '12345678901');
    await tapOn(tester, button(l10n.verifySubmit));

    // The photo's form is there without a look at the list.
    expect(photoSheet, findsOneWidget);
    Navigator.of(tester.element(photoSheet)).pop();
    await settle(tester);
    expect(submit, findsNothing);

    await tapOn(tester, nextPhoto);
    await tapOn(tester, find.text(l10n.kycCaptureDocument));
    await tapOn(tester, find.text(l10n.captureFromLibrary));
    await tapOn(tester, button(l10n.verifySubmit));
    expect(find.byType(BottomSheet), findsNothing);
    expect(nextPhoto, findsNothing);
    expect(tester.widget<SButton>(submit).onPressed, isNotNull);
    await app.dispose(tester);
  });

  testWidgets('on a slow connection the photo follows at once, and nothing is '
      'asked for twice', (tester) async {
    final app = await open(tester, slowly: true, <KycStep>[
      step(KycStepKind.governmentId, KycStepStatus.notStarted),
      step(KycStepKind.idDocumentCapture, KycStepStatus.notStarted),
    ]);
    Future<void> listArrives() async {
      await tester.pump(_SlowList.takes);
      await settle(tester);
    }

    await listArrives();
    await tapOn(tester, nextNumber);
    await enterInto(tester, l10n.verifyIdNumberLabel, '12345678901');
    await tapOn(tester, button(l10n.verifySubmit));
    expect(photoSheet, findsOneWidget);
    Navigator.of(tester.element(photoSheet)).pop();
    await settle(tester);

    // The list still shows the number as missing. Until it is read again
    // nothing here can be opened.
    expect(tester.widget<SButton>(nextNumber).loading, isTrue);
    await tapOn(tester, find.text(l10n.kycStepGovernmentId));
    expect(find.byType(BottomSheet), findsNothing);
    await listArrives();
    expect(tester.widget<SButton>(nextPhoto).loading, isFalse);

    await tapOn(tester, nextPhoto);
    await tapOn(tester, find.text(l10n.kycCaptureDocument));
    await tapOn(tester, find.text(l10n.captureFromLibrary));
    await tapOn(tester, button(l10n.verifySubmit));
    expect(tester.widget<SButton>(nextPhoto).loading, isTrue);
    await tapOn(tester, find.text(l10n.kycStepIdDocumentCapture));
    expect(find.byType(BottomSheet), findsNothing);
    await listArrives();
    expect(tester.widget<SButton>(submit).onPressed, isNotNull);
    await app.dispose(tester);
  });

  testWidgets('while the photo is on its way the form says so', (tester) async {
    final app = await open(tester, <KycStep>[
      step(KycStepKind.governmentId, KycStepStatus.inProgress),
      step(KycStepKind.idDocumentCapture, KycStepStatus.notStarted),
    ]);
    await tapOn(tester, nextPhoto);
    await tapOn(tester, find.text(l10n.kycCaptureDocument));
    app.behavior.latency = const Duration(seconds: 30);
    await tapOn(tester, find.text(l10n.captureFromLibrary));
    expect(find.text(l10n.kycUploading), findsOneWidget);
    expect(find.text(l10n.kycCaptureDocument), findsNothing);

    app.behavior.latency = Duration.zero;
    await tester.pump(const Duration(seconds: 30));
    await settle(tester);
    expect(find.text(l10n.kycCaptured), findsOneWidget);
    expect(find.text(l10n.kycUploading), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a number that waits for its photo is not asked for again', (
    tester,
  ) async {
    // As the server lists it since 20261230120000.
    final app = await open(tester, <KycStep>[
      step(KycStepKind.governmentId, KycStepStatus.inProgress),
      step(KycStepKind.idDocumentCapture, KycStepStatus.notStarted),
    ]);
    expect(nextPhoto, findsOneWidget);
    expect(find.text(l10n.providerVerificationPending), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a photo turned down after the review was asked for', (
    tester,
  ) async {
    final app = await open(tester, submitted: DateTime.utc(2026, 12, 29), [
      step(KycStepKind.governmentId, KycStepStatus.verified),
      step(KycStepKind.idDocumentCapture, KycStepStatus.rejected),
    ]);
    await tapOn(tester, nextPhoto);
    expect(photoSheet, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('what the country does not ask for holds nobody up', (
    tester,
  ) async {
    final app = await open(tester, <KycStep>[
      step(KycStepKind.governmentId, KycStepStatus.inReview),
      step(KycStepKind.idDocumentCapture, KycStepStatus.inReview),
      step(
        KycStepKind.policeClearance,
        KycStepStatus.expired,
        isRequired: false,
      ),
    ]);
    expect(tester.widget<SButton>(submit).onPressed, isNotNull);
    await app.dispose(tester);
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

class _Picker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(const <int>[
      0xFF, 0xD8, // start of a JPEG
      0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, //
      0x11, 0x00,
      0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0x00,
      0xFF, 0xD9,
    ]),
    name: 'id.jpg',
    mimeType: 'image/jpeg',
  );
}
