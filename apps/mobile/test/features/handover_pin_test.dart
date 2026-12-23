import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

const HandoverPinKind pickup = HandoverPinKind.pickup;
const HandoverPinKind delivery = HandoverPinKind.delivery;

/// Hands out a different PIN every time, as `reveal_job_pin` does.
class _Pins extends MockJobProgressRepository {
  _Pins(super.db, super.behavior);

  final List<HandoverPinKind> asked = <HandoverPinKind>[];

  /// The server made the next one, and the phone is told "no connection".
  bool loseAnswer = false;

  @override
  Future<String> revealHandoverPin(
    String jobId, {
    required HandoverPinKind kind,
  }) async {
    asked.add(kind);
    if (loseAnswer) throw const AppError(ErrorCodes.network);
    return '10000${asked.length}';
  }
}

void main() {
  Finder on(HandoverPinKind kind, String text) => find.descendant(
    of: find.byKey(ValueKey<String>('handover-pin-${kind.name}')),
    matching: find.text(text),
  );

  Future<TestApp> start(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
    );
    await signInThroughUi(tester);
    return app;
  }

  // C19: every reveal ends the PIN before it, and one tap asked for both, so
  // checking the pickup PIN killed a delivery PIN already passed on.
  testWidgets('each PIN is asked for alone, and the card says it changes', (
    tester,
  ) async {
    late _Pins pins;
    final app = await start(
      tester,
      overrides: <Override>[
        jobProgressRepositoryProvider.overrideWith(
          (ref) => pins = _Pins(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));

    await reveal(tester, find.text(l10n.detailPinChanges));
    await tapOn(tester, on(delivery, l10n.detailRevealPin));
    expect(on(delivery, '100001'), findsOneWidget);
    expect(pins.asked, <HandoverPinKind>[delivery]);

    await tapOn(tester, on(pickup, l10n.detailRevealPin));
    expect(on(pickup, '100002'), findsOneWidget);
    expect(on(delivery, '100001'), findsOneWidget);

    // V15: a new one, without leaving the page and coming back.
    await tapOn(tester, on(pickup, l10n.detailNewPin));
    expect(on(pickup, '100003'), findsOneWidget);
    expect(on(pickup, '100002'), findsNothing);
    expect(on(delivery, '100001'), findsOneWidget);
    expect(pins.asked, <HandoverPinKind>[delivery, pickup, pickup]);
    expect(find.text(l10n.detailPinChanges), findsOneWidget);
    await app.dispose(tester);
  });

  // The PIN is replaced before the answer comes back, so the one on screen is
  // dead even when the phone is told that nothing happened.
  testWidgets('a new PIN whose answer is lost takes the old one off the card', (
    tester,
  ) async {
    late _Pins pins;
    final app = await start(
      tester,
      overrides: <Override>[
        jobProgressRepositoryProvider.overrideWith(
          (ref) => pins = _Pins(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
    await tapOn(tester, on(delivery, l10n.detailRevealPin));
    await tapOn(tester, on(pickup, l10n.detailRevealPin));
    expect(on(pickup, '100002'), findsOneWidget);

    pins.loseAnswer = true;
    await tapOn(tester, on(pickup, l10n.detailNewPin));
    expect(on(pickup, '100002'), findsNothing);
    expect(on(pickup, l10n.detailPinMayBeOld), findsOneWidget);
    // The other one was not asked for, and is as good as before.
    expect(on(delivery, '100001'), findsOneWidget);
    expect(on(delivery, l10n.detailPinMayBeOld), findsNothing);

    pins.loseAnswer = false;
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tapOn(tester, on(pickup, l10n.detailRevealPin));
    expect(on(pickup, '100004'), findsOneWidget);
    expect(find.text(l10n.detailPinMayBeOld), findsNothing);
    await app.dispose(tester);
  });

  // V15: the last wrong try said "0 attempts remaining", and the one after
  // sent them to support, who have no way to help.
  testWidgets('five wrong PINs send the provider to the customer', (
    tester,
  ) async {
    final app = await start(tester);
    app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
      status: JobStatus.arrived,
    );
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));

    Future<void> enter(String pin) async {
      await tapOn(tester, find.text(l10n.jobActionVerifyPickupPin));
      await tester.enterText(find.byKey(const Key('pin-entry-field')), pin);
      await tapOn(tester, find.byKey(const Key('pin-entry-confirm')));
    }

    for (var left = 4; left >= 0; left--) {
      await enter('00000$left');
      expect(
        find.text(
          left > 0
              ? l10n.pinAttemptsRemaining(left)
              : l10n.errPinAttemptsExceeded,
        ),
        findsOneWidget,
      );
      // The toast covers the button.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
    }
    expect(l10n.errPinAttemptsExceeded, isNot(contains('support')));

    final pin = await app.run(
      tester,
      () => app.container
          .read(jobProgressRepositoryProvider)
          .revealHandoverPin('req-p1', kind: pickup),
    );
    await enter(pin);
    expect(app.database.requests['req-p1']!.status, JobStatus.inProgress);
    await app.dispose(tester);
  });
}
