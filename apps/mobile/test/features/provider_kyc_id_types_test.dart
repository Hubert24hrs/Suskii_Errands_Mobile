import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/labels.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/provider/provider_kyc_step_forms.dart';

/// Keeps what the ID number step submits. Nothing else is called on it.
class _RecordingKyc implements ProviderKycRepository {
  final List<IdDocumentInput> submitted = <IdDocumentInput>[];
  AppError? refusal;

  @override
  Future<ProviderKycProfile> submitStep(
    KycStepKind kind,
    Object input, {
    required String idempotencyKey,
  }) async {
    submitted.add(input as IdDocumentInput);
    if (refusal case final AppError refusal) throw refusal;
    return const ProviderKycProfile(
      userId: 'provider-1',
      kind: ProviderKind.individual,
      serviceCategoryIds: <String>[],
      serviceAreaIds: <String>[],
      steps: <KycStep>[],
      overallStatus: KycStepStatus.inProgress,
    );
  }

  @override
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  }) => throw UnimplementedError();

  @override
  Future<ProviderKycProfile> getKycProfile() => throw UnimplementedError();

  @override
  Stream<ProviderKycProfile> watchKycProfile() => throw UnimplementedError();

  @override
  Future<ProviderKycProfile> saveOnboarding(
    ProviderOnboardingInput input, {
    required String idempotencyKey,
  }) => throw UnimplementedError();

  @override
  Future<PayoutAccountResult> resolvePayoutAccount(PayoutAccountInput input) =>
      throw UnimplementedError();

  @override
  Future<ProviderKycProfile> submitForReview({
    required String idempotencyKey,
  }) => throw UnimplementedError();
}

const CountryPack _rwanda = CountryPack(
  countryCode: 'RW',
  status: CountryStatus.beta,
  currencyCode: 'RWF',
  supportedLanguages: <String>['en'],
  defaultLanguage: 'en',
  launchCities: <String>['Kigali'],
  emergencyNumbers: <EmergencyNumber>[],
  offerTtlSeconds: 600,
  maxNegotiationRounds: 5,
  acceptedIdTypes: <String>['national_id', 'passport'],
);

/// A pack from a server that predates `accepted_id_types` in the bootstrap.
const CountryPack _withoutKinds = CountryPack(
  countryCode: 'NG',
  status: CountryStatus.live,
  currencyCode: 'NGN',
  supportedLanguages: <String>['en'],
  defaultLanguage: 'en',
  launchCities: <String>['Lagos'],
  emergencyNumbers: <EmergencyNumber>[],
  offerTtlSeconds: 600,
  maxNegotiationRounds: 5,
);

AppBootstrap _bootstrapIn(CountryPack pack) => AppBootstrap(
  countryPack: pack,
  featureFlags: const <String, bool>{},
  voiceLanguages: const <String, bool>{},
  minSupportedAppVersion: '0.0.0',
  unreadNotifications: 0,
  serverTime: DateTime.utc(2026, 12, 20),
);

/// 2026-12-20: the ID number step offered Nigeria's five kinds everywhere,
/// and in Rwanda the server refuses three of them. The picker now offers
/// the kinds in the person's country pack, in the pack's order.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final dropdown = find.byType(DropdownMenu<String>);
  final idNumber = find.descendant(
    of: find.byType(STextField),
    matching: find.byType(TextField),
  );

  /// Opens the ID number step as the KYC checklist does, in a sheet, over a
  /// bootstrap that resolves when [bootstrap] does.
  Future<_RecordingKyc> openIdNumberStep(
    WidgetTester tester,
    Future<AppBootstrap> bootstrap, {
    KycStepKind kind = KycStepKind.governmentId,
  }) async {
    final kyc = _RecordingKyc();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bootstrapProvider.overrideWith((ref) => bootstrap),
          providerKycRepositoryProvider.overrideWithValue(kyc),
        ],
        child: MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => KycStepForm(kind: kind),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return kyc;
  }

  List<DropdownMenuEntry<String>> entries(WidgetTester tester) =>
      tester.widget<DropdownMenu<String>>(dropdown).dropdownMenuEntries;

  Future<void> submit(WidgetTester tester, String number) async {
    await tester.enterText(idNumber, number);
    await tester.pump();
    await tester.tap(find.text(l10n.verifySubmit));
    await tester.pumpAndSettle();
  }

  testWidgets('the ID photo step asks for the photo only, and cannot be sent '
      'without one', (tester) async {
    // It used to repeat the ID type and number fields and refuse to send
    // without a number, which the server never received: only the photo is
    // submitted for this step.
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_rwanda)),
      kind: KycStepKind.idDocumentCapture,
    );

    expect(dropdown, findsNothing);
    expect(idNumber, findsNothing);
    expect(find.text(l10n.kycCaptureDocument), findsOneWidget);

    await tester.tap(find.text(l10n.verifySubmit));
    await tester.pumpAndSettle();
    expect(kyc.submitted, isEmpty);
  });

  testWidgets('a Rwandan is offered National ID and passport, and nothing '
      'else', (tester) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_rwanda)),
    );

    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.value),
      <String>['national_id', 'passport'],
    );
    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.label),
      <String>[l10n.idNationalId, l10n.idPassport],
    );
    expect(find.text(l10n.idBvn), findsNothing);

    // The first kind is chosen until the person picks another, and it goes
    // to the server under the pack's own name.
    await submit(tester, '1199880012345678');
    expect(kyc.submitted.single.idType, 'national_id');
    expect(kyc.submitted.single.idNumber, '1199880012345678');
  });

  testWidgets('a passport picked in Rwanda is sent as the pack names it', (
    tester,
  ) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_rwanda)),
    );

    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, l10n.idPassport).last);
    await tester.pumpAndSettle();

    await submit(tester, 'PC1234567');
    expect(kyc.submitted.single.idType, 'passport');
  });

  testWidgets('a pack that names no kinds offers the list from before', (
    tester,
  ) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_withoutKinds)),
    );

    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.value),
      fallbackIdTypes,
    );
    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.label),
      <String>[l10n.idNin, l10n.idPassport, l10n.idDriversLicence],
    );

    await submit(tester, '12345678901');
    expect(kyc.submitted.single.idType, 'nin');
  });

  testWidgets('a pack whose kinds have no words here offers none, and nothing '
      'is sent', (tester) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(
        _bootstrapIn(
          _rwanda.copyWith(acceptedIdTypes: const <String>['forest_id']),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(entries(tester), isEmpty);
    await submit(tester, '1199880012345678');
    expect(kyc.submitted, isEmpty);
  });

  testWidgets('a NIN or BVN that has not eleven digits is not sent', (
    tester,
  ) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_withoutKinds)),
    );
    await submit(tester, '12345');
    expect(kyc.submitted, isEmpty);
    expect(find.text(l10n.verifyIdElevenDigits), findsOneWidget);

    // Correcting it clears the line; spaces are how people copy it.
    await submit(tester, '1234 567 8901');
    expect(find.text(l10n.verifyIdElevenDigits), findsNothing);
    expect(kyc.submitted.single.idNumber, '1234 567 8901');
  });

  testWidgets('a number the server refuses is said in words about it', (
    tester,
  ) async {
    final kyc = await openIdNumberStep(
      tester,
      Future<AppBootstrap>.value(_bootstrapIn(_rwanda)),
    );
    kyc.refusal = const AppError(ErrorCodes.invalidArgument);
    await submit(tester, '123');
    expect(find.text(l10n.errIdNumberRefused), findsOneWidget);
    expect(find.text(l10n.errInvalidInput), findsNothing);
  });

  testWidgets('a pack that arrives after the step opens replaces the list', (
    tester,
  ) async {
    final bootstrap = Completer<AppBootstrap>();
    final kyc = await openIdNumberStep(tester, bootstrap.future);
    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.value),
      fallbackIdTypes,
    );

    bootstrap.complete(_bootstrapIn(_rwanda));
    await tester.pumpAndSettle();

    expect(
      entries(tester).map((DropdownMenuEntry<String> e) => e.value),
      <String>['national_id', 'passport'],
    );
    // The field shows the kind that will be sent, not the old list's first.
    final shown = tester.widget<TextField>(
      find.descendant(of: dropdown, matching: find.byType(TextField)),
    );
    expect(shown.controller!.text, l10n.idNationalId);
    await submit(tester, '1199880012345678');
    expect(kyc.submitted.single.idType, 'national_id');
  });

  group('idTypeLabel', () {
    test("every kind in the server's packs has its own label", () {
      expect(idTypeLabel(l10n, 'nin'), l10n.idNin);
      expect(idTypeLabel(l10n, 'bvn'), l10n.idBvn);
      expect(idTypeLabel(l10n, 'voters_card'), l10n.idVotersCard);
      expect(idTypeLabel(l10n, 'drivers_licence'), l10n.idDriversLicence);
      expect(idTypeLabel(l10n, 'passport'), l10n.idPassport);
      expect(idTypeLabel(l10n, 'national_id'), 'National ID');
      expect(idTypeLabel(l10n, 'ghana_card'), l10n.idGhanaCard);
      expect(idTypeLabel(l10n, 'sa_id'), l10n.idSaId);
    });

    test('the older spellings read the same', () {
      expect(idTypeLabel(l10n, 'votersCard'), l10n.idVotersCard);
      expect(idTypeLabel(l10n, 'driversLicence'), l10n.idDriversLicence);
      expect(idTypeLabel(l10n, 'drivers_license'), l10n.idDriversLicence);
      expect(idTypeLabel(l10n, 'intl_passport'), l10n.idPassport);
    });

    test('a kind with no label reads as words, not as a key', () {
      expect(idTypeLabel(l10n, 'alien_id'), 'Alien ID');
      expect(idTypeLabel(l10n, 'residencePermit'), 'Residence permit');
      expect(idTypeLabel(l10n, 'ECOWAS-card'), 'Ecowas card');
      expect(idTypeLabel(l10n, ''), '');
    });
  });
}
