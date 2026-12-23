import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/wallet_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Lets a call through and then loses its answer, once: the server did it and
/// the phone was told "no connection".
class _Line {
  bool dropNext = false;

  /// Holds the answers back until it completes.
  Completer<void>? slow;

  Future<T> call<T>(Future<T> Function() run) async {
    final answer = await run();
    await slow?.future;
    if (dropNext) {
      dropNext = false;
      throw const AppError(ErrorCodes.network);
    }
    return answer;
  }
}

class _Jobs extends MockJobProgressRepository {
  _Jobs(super.db, super.behavior, this.line);

  final _Line line;

  @override
  Future<JobRequest> requestStatusChange(
    String jobId,
    JobStatus target, {
    required String idempotencyKey,
    GeoPoint? location,
    String? reasonCode,
  }) => line(
    () => super.requestStatusChange(
      jobId,
      target,
      idempotencyKey: idempotencyKey,
      location: location,
      reasonCode: reasonCode,
    ),
  );
}

class _Chat extends MockChatRepository {
  _Chat(super.db, super.behavior, this.line);

  final _Line line;

  @override
  Future<ChatMessage> sendMessage({
    required String jobId,
    required ChatMessageType type,
    required String idempotencyKey,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  }) => line(
    () => super.sendMessage(
      jobId: jobId,
      type: type,
      idempotencyKey: idempotencyKey,
      text: text,
      mediaPath: mediaPath,
      location: location,
    ),
  );
}

class _Support extends MockSupportRepository {
  _Support(super.db, super.behavior, this.line);

  final _Line line;

  @override
  Future<SupportTicket> replyToTicket(
    String ticketId,
    String body, {
    required String idempotencyKey,
  }) => line(
    () => super.replyToTicket(ticketId, body, idempotencyKey: idempotencyKey),
  );
}

class _Wallet extends MockWalletRepository {
  _Wallet(super.db, super.behavior, this.line);

  final _Line line;

  @override
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  }) => line(
    () => super.requestWithdrawal(amount, idempotencyKey: idempotencyKey),
  );
}

/// The phone stands at `req-p1`'s pickup.
class _AtPickup implements DeviceLocation {
  const _AtPickup();

  static const GeoPoint point = GeoPoint(latitude: 6.4478, longitude: 3.4731);

  @override
  Future<bool> canAsk() async => false;

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(point);

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => point;

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) =>
      const Stream<LiveFix>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// V5: one key served every step, so a step whose answer was lost left its
/// key to the next one, which the server then refused on every tap.
void main() {
  late _Line line;
  setUp(() => line = _Line());

  Future<TestApp> signedIn(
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

  testWidgets('the next job step goes through after a lost answer', (
    tester,
  ) async {
    final app = await signedIn(
      tester,
      overrides: <Override>[
        jobProgressRepositoryProvider.overrideWith(
          (ref) => _Jobs(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            line,
          ),
        ),
        deviceLocationProvider.overrideWithValue(const _AtPickup()),
      ],
    );
    JobStatus status() => app.database.requests['req-p1']!.status;
    app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
      status: JobStatus.assigned,
    );
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));

    line.dropNext = true;
    await tapOn(tester, find.text(l10n.jobActionStartJourney));
    expect(status(), JobStatus.enRoute, reason: 'the step itself landed');
    expect(find.text(l10n.errNetwork), findsWidgets);

    await tapOn(tester, find.text(l10n.jobActionArrived));
    expect(status(), JobStatus.arrived);
    await app.dispose(tester);
  });

  testWidgets('an edited chat message is sent after a lost answer', (
    tester,
  ) async {
    final app = await signedIn(
      tester,
      overrides: <Override>[
        chatRepositoryProvider.overrideWith(
          (ref) => _Chat(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            line,
          ),
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.customerRequestChatPath('req-2'));
    final box = find.byType(TextField).last;
    Future<void> send(String text) async {
      await tester.enterText(box, text);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await settle(tester);
    }

    line.dropNext = true;
    await send('I am at the gate');
    await send('I am at the back gate');
    expect(
      app.database.chats['req-2']!.map((m) => m.text),
      containsAllInOrder(<String>['I am at the gate', 'I am at the back gate']),
    );
    await app.dispose(tester);
  });

  testWidgets('an edited support reply is sent after a lost answer', (
    tester,
  ) async {
    final app = await signedIn(
      tester,
      overrides: <Override>[
        supportRepositoryProvider.overrideWith(
          (ref) => _Support(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
            line,
          ),
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.customerSupportTicketPath('ticket-1'));
    Future<void> send(String text) async {
      await tester.enterText(find.byType(TextField).last, text);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await settle(tester);
    }

    line.dropNext = true;
    await send('It is still wrong');
    await send('It is still wrong, here is the reference');
    expect(
      app.database.tickets['ticket-1']!.messages.map((m) => m.body),
      contains('It is still wrong, here is the reference'),
    );
    await app.dispose(tester);
  });

  // The key went with the sheet: opened again, it sent the money a second
  // time, from a page that still showed the balance before the first.
  group('a withdrawal', () {
    const asked = Money(-500000, 'NGN');

    Future<TestApp> wallet(WidgetTester tester) async {
      final app = await signedIn(
        tester,
        overrides: <Override>[
          walletRepositoryProvider.overrideWith(
            (ref) => _Wallet(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
              line,
            ),
          ),
        ],
      );
      await goTo(tester, app, AppRoutes.customerWallet);
      return app;
    }

    int sent(TestApp app) => app
        .database
        .walletTransactions[app.behavior.currentUserId]!
        .where((t) => t.amount == asked)
        .length;

    Future<void> withdraw(WidgetTester tester) async {
      await tapOn(tester, find.text(l10n.walletWithdraw));
      await enterInto(tester, '${l10n.walletWithdrawAmount} (NGN)', '5000');
      await tapOn(tester, find.text(l10n.walletWithdrawCta));
    }

    Future<void> close(WidgetTester tester) async {
      Navigator.of(tester.element(find.byType(WithdrawSheet))).pop();
      await settle(tester);
    }

    testWidgets('whose answer was lost shows on the page, and is not sent '
        'again', (tester) async {
      final app = await wallet(tester);
      line.dropNext = true;
      await withdraw(tester);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      await close(tester);
      expect(find.text(asked.format()), findsOneWidget);

      await withdraw(tester);
      expect(find.text(l10n.walletWithdrawSent), findsOneWidget);
      expect(sent(app), 1);

      // Answered for now, so asking once more is another withdrawal.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      await withdraw(tester);
      expect(sent(app), 2);
      await app.dispose(tester);
    });

    testWidgets('to another account since is refused once, not for good', (
      tester,
    ) async {
      final app = await wallet(tester);
      line.dropNext = true;
      await withdraw(tester);
      await close(tester);
      final accounts = app.database.payoutAccounts[app.behavior.currentUserId]!;
      final first = accounts.single;
      accounts
        ..[0] = first.copyWith(isDefault: false)
        ..add(
          PayoutAccount(
            id: 'pa-ada-2',
            countryCode: first.countryCode,
            rail: first.rail,
            institutionCode: first.institutionCode,
            holderName: first.holderName,
            isDefault: true,
            verifiedAt: first.verifiedAt,
            nameCheck: first.nameCheck,
            createdAt: first.createdAt,
          ),
        );

      await withdraw(tester);
      expect(find.text(l10n.errIdempotencyKeyReused), findsOneWidget);
      expect(sent(app), 1);
      await tapOn(tester, find.text(l10n.walletWithdrawCta));
      expect(find.text(l10n.walletWithdrawSent), findsOneWidget);
      expect(sent(app), 2);
      await app.dispose(tester);
    });

    testWidgets('answered after the sheet was pulled down shows on the page', (
      tester,
    ) async {
      final app = await wallet(tester);
      final answer = line.slow = Completer<void>();
      await withdraw(tester);
      await close(tester);
      expect(find.text(asked.format()), findsNothing);
      answer.complete();
      await settle(tester);
      expect(find.text(asked.format()), findsOneWidget);
      await app.dispose(tester);
    });
  });
}
