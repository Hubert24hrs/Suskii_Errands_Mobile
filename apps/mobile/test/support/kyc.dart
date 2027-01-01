import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/provider/provider_id_form.dart';

import 'drive.dart';
import 'harness.dart';

final AppLocalizations _l10n = lookupAppLocalizations(const Locale('en'));

/// Stands in for the phone's camera and gallery. Every picture is one byte
/// longer than the one before, so a test can tell which one was sent.
class FakePicker extends ImagePickerPlatform {
  int taken = 0;

  /// The length of picture number [n], counted from one, as the server
  /// stores it.
  static int lengthOf(int n) => _head.length + n + 2;

  static const List<int> _head = <int>[
    0xFF, 0xD8, // start of a JPEG
    0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, //
    0x11, 0x00,
    0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
  ];

  /// Takes the place of the phone's own until the test is over.
  static FakePicker install() {
    final previous = ImagePickerPlatform.instance;
    final picker = FakePicker();
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = previous);
    return picker;
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    taken++;
    return XFile.fromData(
      Uint8List.fromList(<int>[
        ..._head,
        ...List<int>.filled(taken, 0x00),
        0xFF, 0xD9, // its end
      ]),
      name: 'id$taken.jpg',
      mimeType: 'image/jpeg',
    );
  }
}

KycStep kycStep(
  KycStepKind kind,
  KycStepStatus status, {
  String? idType,
  String? reason,
  bool isRequired = true,
  DateTime? submittedAt,
}) => KycStep(
  kind: kind,
  status: status,
  attemptCount: status == KycStepStatus.notStarted ? 0 : 1,
  idType: idType,
  rejectionReasonKey: reason,
  isRequired: isRequired,
  submittedAt: submittedAt,
);

/// The two halves of an ID.
List<KycStep> idHalves(
  KycStepStatus number,
  KycStepStatus photo, {
  String? idType = 'nin',
  String? numberReason,
  String? photoReason,
}) => <KycStep>[
  kycStep(
    KycStepKind.governmentId,
    number,
    idType:
        number == KycStepStatus.notStarted || number == KycStepStatus.rejected
        ? null
        : idType,
    reason: numberReason,
  ),
  kycStep(KycStepKind.idDocumentCapture, photo, reason: photoReason),
];

final List<KycStep> idNotStarted = idHalves(
  KycStepStatus.notStarted,
  KycStepStatus.notStarted,
);

/// Signed in, on the page of somebody whose country asks for [steps].
Future<TestApp> openKyc(
  WidgetTester tester,
  List<KycStep> steps, {
  KycStepStatus overall = KycStepStatus.inProgress,
  DateTime? submitted,
  bool detailsAsked = false,
  CountryPack? pack,
  bool firstRun = false,
  void Function(TestApp app)? prepare,
  ThemeMode themeMode = ThemeMode.dark,
  double textScale = 1,
  Size size = kPhoneSize,
  List<Override> overrides = const <Override>[],
}) async {
  FakePicker.install();
  final app = await TestApp.pump(
    tester,
    themeMode: themeMode,
    overrides: overrides,
  );
  final id = app.behavior.currentUserId;
  // Nobody at Suskii is quicker than the test, and the timer ends in the two
  // minutes TestApp.dispose gives it.
  app.behavior
    ..kycReviewDelay = const Duration(seconds: 110)
    ..idDetailsAsked = detailsAsked;
  if (pack != null) {
    app.database.countryPacks[pack.countryCode] = pack;
    app.database.users[id] = app.database.users[id]!.copyWith(
      countryCode: pack.countryCode,
    );
  }
  app.database.kycProfiles[id] = ProviderKycProfile(
    userId: id,
    kind: ProviderKind.individual,
    serviceCategoryIds: const <String>[],
    serviceAreaIds: const <String>[],
    steps: steps,
    overallStatus: overall,
    submittedForReviewAt: submitted,
  );
  prepare?.call(app);
  await signInThroughUi(tester);
  onPhone(tester, size: size, textScale: textScale);
  app.container.invalidate(bootstrapProvider);
  await settle(tester);
  await goTo(
    tester,
    app,
    '${AppRoutes.providerKyc}${firstRun ? '?firstRun=1' : ''}',
  );
  return app;
}

/// From here on the phone is this small, or its text this large. For after the
/// sign in, which is not what these tests are about.
void onPhone(WidgetTester tester, {required Size size, double textScale = 1}) {
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
}

/// The button with [label], also while it is busy and draws a spinner.
Finder kycButton(String label) =>
    find.byWidgetPredicate((Widget w) => w is SButton && w.label == label);

/// The line of Profile that says how the person's verification stands.
final Finder statusLine = find.widgetWithText(
  ListTile,
  _l10n.providerStatusLabel,
);

/// The same line, with [word] in it.
Finder statusOnProfile(String word) =>
    find.descendant(of: statusLine, matching: find.text(word));

final Finder kycNext = find.byKey(const ValueKey<String>('kyc.next'));
final Finder idTile = find.byKey(const ValueKey<String>('kyc.id'));
final Finder idForm = find.byType(ProviderIdForm);
final Finder idSend = find.byKey(const ValueKey<String>('id.send'));
final Finder idPhoto = find.byKey(const ValueKey<String>('id.photo'));
final Finder idPicture = find.byKey(const ValueKey<String>('id.picture'));
final Finder idKind = find.byType(DropdownMenu<String>);
final Finder birthDay = find.byKey(const ValueKey<String>('id.birthDay'));
final Finder birthMonth = find.byKey(const ValueKey<String>('id.birthMonth'));
final Finder birthYear = find.byKey(const ValueKey<String>('id.birthYear'));

/// Picks a kind of ID from the form's list.
Future<void> chooseKind(WidgetTester tester, String label) async {
  await tapOn(tester, idKind);
  await tester.tap(find.widgetWithText(MenuItemButton, label).last);
  await settle(tester);
}

/// Answers the three parts of the birth date.
Future<void> enterBirthDate(
  WidgetTester tester,
  String day,
  String month,
  String year,
) async {
  await reveal(tester, birthDay);
  await tester.enterText(birthDay, day);
  await tapOn(tester, birthMonth);
  // Under the picture, where it is the eleventh or the twelfth.
  final named = find.widgetWithText(MenuItemButton, month).last;
  await tester.ensureVisible(named);
  await settle(tester);
  await tester.tap(named);
  await settle(tester);
  await reveal(tester, birthYear);
  await tester.enterText(birthYear, year);
  await settle(tester);
}

/// Takes a picture of the ID, or takes it again.
Future<void> takePhoto(WidgetTester tester) async {
  await tapOn(tester, idPhoto);
  await tester.tap(find.text(_l10n.captureFromLibrary));
  await settle(tester);
}

/// How the signed-in person's verification stands on the server, in both of its
/// words: the account's own, and the one of the start-up data that Profile
/// shows.
void setStanding(TestApp app, VerificationStatus status) {
  final me = app.behavior.currentUserId;
  final now = app.database.users[me]!.copyWith(
    providerVerification: status,
    providerStatus: null,
  );
  app.database.users[me] = now.copyWith(
    providerStatus: now.effectiveProviderStatus,
  );
}

/// The person's own profile as the server has it.
ProviderKycProfile kycOf(TestApp app) =>
    app.database.kycProfiles[app.behavior.currentUserId]!;

KycStepStatus statusOf(TestApp app, KycStepKind kind) =>
    kycOf(app).steps.firstWhere((KycStep s) => s.kind == kind).status;

/// How many whole forms the server has taken from anybody today.
int formsTaken(TestApp app) =>
    app.database.idFormsTaken.values.fold(0, (int sum, int n) => sum + n);
