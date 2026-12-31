import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
import '../support/kyc.dart';

/// No company checks faces for Suskii yet. The stand-in that says yes to
/// anybody belongs to the demo build; with a server both places say plainly
/// that there is no such check.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final unavailable = find.text(l10n.faceCheckUnavailableTitle);

  /// What a build with a server has in its place.
  final Override none = identityVerificationAdapterProvider.overrideWithValue(
    null,
  );

  test('a build with a server has none, the demo build has the stand-in', () {
    IdentityVerificationAdapter? adapter(SupabaseGateway? gateway) {
      final container = ProviderContainer(
        overrides: [
          sessionUserIdProvider.overrideWithValue('user-ada'),
          supabaseGatewayProvider.overrideWithValue(gateway),
        ],
      );
      addTearDown(container.dispose);
      return container.read(identityVerificationAdapterProvider);
    }

    expect(adapter(_Server()), isNull);
    expect(adapter(null), isA<MockIdentityVerificationAdapter>());
  });

  group('the check of a customer', () {
    Future<TestApp> open(
      WidgetTester tester, {
      KycStepStatus? status,
      List<Override> overrides = const <Override>[],
    }) async {
      final app = await TestApp.pump(tester, overrides: overrides);
      final sessions = app.database.verificationSessions;
      final me = app.behavior.currentUserId;
      if (status == null) {
        sessions.remove(me);
      } else {
        sessions[me] = VerificationSession(
          id: 'vs-1',
          kind: KycStepKind.customerFacial,
          status: status,
          updatedAt: DateTime.utc(2026, 12, 31),
        );
      }
      await signInThroughUi(tester);
      await goTo(tester, app, AppRoutes.verifyCustomer);
      return app;
    }

    testWidgets('asks for no consent and opens no camera without one', (
      tester,
    ) async {
      for (final status in <KycStepStatus?>[
        null,
        KycStepStatus.consentPending,
        KycStepStatus.inProgress,
        KycStepStatus.rejected,
      ]) {
        final app = await open(tester, status: status, overrides: [none]);
        expect(unavailable, findsOneWidget, reason: '$status');
        expect(find.text(l10n.faceCheckUnavailableBody), findsOneWidget);
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(find.byType(SButton), findsNothing);
        await app.dispose(tester);
      }
    });

    testWidgets('and still says what was decided before', (tester) async {
      final app = await open(
        tester,
        status: KycStepStatus.verified,
        overrides: [none],
      );
      expect(find.text(l10n.verifySuccessTitle), findsOneWidget);
      expect(unavailable, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('begins with the consent in the demo build', (tester) async {
      final app = await open(tester);
      expect(find.byType(CheckboxListTile), findsOneWidget);
      // It says what is done, and promises no partner that there is not.
      expect(find.text(l10n.verifyConsentBody), findsOneWidget);
      expect(l10n.verifyConsentBody.toLowerCase(), isNot(contains('partner')));
      expect(unavailable, findsNothing);
      await app.dispose(tester);
    });
  });

  group('the face step of a provider', () {
    final face = <KycStep>[
      kycStep(KycStepKind.providerFacial, KycStepStatus.notStarted),
    ];

    testWidgets('says that there is no such check', (tester) async {
      final app = await openKyc(tester, face, overrides: [none]);
      await tapOn(tester, kycNext);
      final sheet = find.byType(BottomSheet);
      expect(find.descendant(of: sheet, matching: unavailable), findsOneWidget);
      expect(
        find.descendant(of: sheet, matching: find.byType(SButton)),
        findsNothing,
      );
      await app.dispose(tester);
    });

    testWidgets('is there in the demo build', (tester) async {
      final app = await openKyc(tester, face);
      await tapOn(tester, kycNext);
      expect(unavailable, findsNothing);
      await tapOn(tester, kycButton(l10n.verifyLivenessTitle));
      expect(statusOf(app, KycStepKind.providerFacial), KycStepStatus.inReview);
      await app.dispose(tester);
    });
  });
}

/// Stands for any real server: nothing here calls it.
class _Server implements SupabaseGateway {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
