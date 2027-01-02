import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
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

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Counts how often the start-up data is read.
class _Bootstrap extends MockBootstrapRepository {
  _Bootstrap(super.db, super.behavior, this.reads);

  final List<String?> reads;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) {
    reads.add(countryCode);
    return super.getBootstrap(countryCode: countryCode);
  }
}

class _Kyc extends MockProviderKycRepository {
  _Kyc(super.db, super.behavior, this.line);

  final _Line line;

  @override
  Future<ProviderKycProfile> getKycProfile() async {
    if (line.down) throw const AppError(ErrorCodes.network);
    return super.getKycProfile();
  }

  @override
  Future<ProviderKycProfile> saveOnboarding(
    ProviderOnboardingInput input, {
    required String idempotencyKey,
  }) async {
    await line.saving?.future;
    return super.saveOnboarding(input, idempotencyKey: idempotencyKey);
  }
}

class _Line {
  bool down = false;

  /// Holds the answer to a save until it is let go.
  Completer<void>? saving;
}

/// V14: provider setup opened blank for somebody who had been through it, and
/// saving replaced their services, states and vehicle with what it showed.
void main() {
  final reads = <String?>[];
  final line = _Line();
  setUp(() {
    reads.clear();
    line
      ..down = false
      ..saving = null;
  });

  Future<TestApp> signedIn(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      size: const Size(390, 1600),
      overrides: <Override>[
        bootstrapRepositoryProvider.overrideWith(
          (ref) => _Bootstrap(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            reads,
          ),
        ),
        providerKycRepositoryProvider.overrideWith(
          (ref) => _Kyc(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            line,
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    return app;
  }

  /// What the person saved on an earlier visit, in the pack's own codes.
  Future<List<String>> saved(
    WidgetTester tester,
    TestApp app, {
    int states = 1,
    List<String> services = const <String>['shopping', 'errands_delivery'],
    KycStepStatus overall = KycStepStatus.inProgress,
  }) async {
    final pack = app.container.read(bootstrapProvider).value!.countryPack;
    final codes = <String>[
      for (final area in pack.serviceAreas.reversed.take(states)) area.code,
    ];
    final profile = await app.run(
      tester,
      () => app.container.read(providerKycRepositoryProvider).getKycProfile(),
    );
    app.database.kycProfiles[profile.userId] = profile.copyWith(
      serviceCategoryIds: services,
      serviceAreaIds: codes,
      vehicleType: VehicleType.motorcycle,
      overallStatus: overall,
    );
    return codes;
  }

  ProviderKycProfile stored(TestApp app) =>
      app.database.kycProfiles[app.behavior.currentUserId]!;

  testWidgets('opens with what was saved, and keeps it', (tester) async {
    final app = await signedIn(tester);
    final codes = await saved(tester, app);
    await goTo(tester, app, AppRoutes.providerOnboarding);

    expect(find.text(l10n.servicePickerSelectedCount(2)), findsOneWidget);
    expect(find.text(l10n.vehicleMotorcycle), findsWidgets);
    final before = reads.length;
    await tapOn(tester, find.text(l10n.actionContinue));

    expect(stored(app).serviceCategoryIds, <String>[
      'errands_delivery',
      'shopping',
    ]);
    expect(stored(app).serviceAreaIds, codes);
    expect(stored(app).vehicleType, VehicleType.motorcycle);
    // The reminder on the home goes by the start-up data.
    expect(reads.length, greaterThan(before));
    await app.dispose(tester);
  });

  testWidgets('the home knows too when the page was left before the answer', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await saved(tester, app);
    await goTo(tester, app, AppRoutes.providerOnboarding);
    final saving = line.saving = Completer<void>();
    await tapOn(tester, find.text(l10n.actionContinue));
    await goTo(tester, app, AppRoutes.customerHome);
    final before = reads.length;

    saving.complete();
    await settle(tester);
    expect(reads.length, greaterThan(before));
    await app.dispose(tester);
  });

  testWidgets('names several saved states, and keeps them all', (tester) async {
    final app = await signedIn(tester);
    final codes = await saved(tester, app, states: 2);
    await goTo(tester, app, AppRoutes.providerOnboarding);
    final pack = app.container.read(bootstrapProvider).value!.countryPack;
    final names = <String>[
      for (final area in pack.serviceAreas)
        if (codes.contains(area.code)) area.name,
    ];
    expect(names, hasLength(2));
    expect(find.text(l10n.providerStatesSaved(names.join(', '))), findsOne);
    await tapOn(tester, find.text(l10n.actionContinue));
    expect(stored(app).serviceAreaIds.toSet(), codes.toSet());
    await app.dispose(tester);
  });

  testWidgets('a service withdrawn since does not stop the save', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await saved(tester, app, services: <String>['shopping', 'withdrawn']);
    await goTo(tester, app, AppRoutes.providerOnboarding);
    await tapOn(tester, find.text(l10n.actionContinue));
    expect(stored(app).serviceCategoryIds, <String>['shopping']);
    await app.dispose(tester);
  });

  testWidgets('what staff approved is shown and not sent again', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await saved(tester, app, overall: KycStepStatus.verified);
    await goTo(tester, app, AppRoutes.providerOnboarding);
    expect(find.text(l10n.vehicleMotorcycle), findsOneWidget);
    expect(find.text(l10n.providerVehicleFixed), findsOneWidget);
    expect(find.byType(DropdownMenu<VehicleType>), findsNothing);
    await tapOn(tester, find.text(l10n.actionSave));
    expect(find.text(l10n.settingsSaved), findsOneWidget);
    expect(stored(app).vehicleType, VehicleType.motorcycle);
    await app.dispose(tester);
  });

  // "Verification in progress" for somebody nobody was checking, and the tap
  // led back to the form they had filled in already (2026-12-25).
  testWidgets('the profile leads from there to the documents', (tester) async {
    final app = await signedIn(tester);
    final db = app.database;
    final me = app.behavior.currentUserId;
    // Nothing was sent yet.
    db.kycProfiles.remove(me);
    final status = find.widgetWithText(ListTile, l10n.providerStatusLabel);
    for (final (ProviderStatus stand, String words, String page)
        in <(ProviderStatus, String, String)>[
          (
            ProviderStatus.notRegistered,
            l10n.providerStatusNotRegistered,
            AppRoutes.providerOnboarding,
          ),
          (
            ProviderStatus.pendingVerification,
            // The words of the page it leads to.
            l10n.kycStatusNotStarted,
            AppRoutes.providerKyc,
          ),
        ]) {
      db.users[me] = db.users[me]!.copyWith(
        providerVerification: VerificationStatus.unverified,
        providerStatus: stand,
      );
      app.container.invalidate(bootstrapProvider);
      await settle(tester);
      await goTo(tester, app, AppRoutes.customerProfile);
      expect(
        find.descendant(of: status, matching: find.text(words)),
        findsOneWidget,
      );
      await tapOn(tester, status);
      expect(
        app.container.read(routerProvider).state.uri.path,
        page,
        reason: stand.name,
      );
    }
    await app.dispose(tester);
  });

  // Signing up with an email never asked for a name, so a customer read "You're
  // negotiating with ." and an offer card with nobody on it.
  testWidgets('somebody without a name gives one before they can go on', (
    tester,
  ) async {
    final app = await signedIn(tester);
    final db = app.database;
    final me = app.behavior.currentUserId;
    db.users[me] = db.users[me]!.copyWith(displayName: '');
    await app.run(
      tester,
      () => app.container
          .read(authRepositoryProvider)
          .signInWithPassword('ada@example.com', 'letters-and-1'),
    );
    await saved(tester, app);
    await goTo(tester, app, AppRoutes.providerOnboarding);
    expect(find.text(l10n.providerNameHelp), findsOneWidget);

    final name = find.byKey(const ValueKey<String>('onboarding.name'));
    final next = find.widgetWithText(SButton, l10n.actionContinue);
    for (final nothing in <String>['', '   ']) {
      await tester.enterText(name, nothing);
      await settle(tester);
      expect(tester.widget<SButton>(next).onPressed, isNull);
    }
    // A business is known to customers by its own name.
    await tapOn(tester, find.text(l10n.providerKindBusiness));
    expect(name, findsNothing);
    await tapOn(tester, find.text(l10n.providerKindIndividual));

    await tester.enterText(name, ' Chidi Obi ');
    await settle(tester);
    await tapOn(tester, next);
    expect(db.users[me]!.displayName, 'Chidi Obi');
    expect(stored(app).serviceCategoryIds, hasLength(2));
    await app.dispose(tester);
  });

  testWidgets('a name already given is there', (tester) async {
    final app = await signedIn(tester);
    await saved(tester, app);
    final given = app.database.users[app.behavior.currentUserId]!.displayName;
    await goTo(tester, app, AppRoutes.providerOnboarding);
    expect(find.widgetWithText(TextField, given), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('nothing can be saved before it has been read', (tester) async {
    final app = await signedIn(tester);
    await saved(tester, app);
    line.down = true;
    await goTo(tester, app, AppRoutes.providerOnboarding);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(find.widgetWithText(SButton, l10n.actionContinue), findsNothing);
    // Alone after sign up, a page that cannot load still has a way on.
    expect(
      find.byKey(const ValueKey<String>('onboarding.notNow')),
      findsOneWidget,
    );

    line.down = false;
    await tapOn(tester, find.text(l10n.actionRetry));
    expect(find.text(l10n.servicePickerSelectedCount(2)), findsOneWidget);
    await app.dispose(tester);
  });
}
