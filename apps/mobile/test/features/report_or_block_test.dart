import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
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

/// The mock's safety repository with a block that can fail, and the keys the
/// reports came with.
class _Safety implements SafetyRepository {
  _Safety(this.inner);

  final SafetyRepository inner;

  /// How many more blocks go through before one fails; null is all of them.
  int? blocksLeft;
  final List<String> reportKeys = <String>[];

  @override
  Future<void> reportUser({
    required String userId,
    required String requestId,
    required UserReportReason reason,
    required String idempotencyKey,
    String? details,
  }) {
    reportKeys.add(idempotencyKey);
    return inner.reportUser(
      userId: userId,
      requestId: requestId,
      reason: reason,
      idempotencyKey: idempotencyKey,
      details: details,
    );
  }

  @override
  Future<void> blockUser(String userId, {UserReportReason? reason}) async {
    final left = blocksLeft;
    if (left == 0) throw const AppError(ErrorCodes.network);
    if (left != null) blocksLeft = left - 1;
    return inner.blockUser(userId, reason: reason);
  }

  @override
  Future<void> unblockUser(String userId) => inner.unblockUser(userId);

  @override
  Future<bool> hasBlocked(String userId) => inner.hasBlocked(userId);

  @override
  Stream<SosAlert?> watchActiveSos(String jobId) => inner.watchActiveSos(jobId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// B15: the terms send people to a report button on the job, and no job had
/// one.
void main() {
  /// Under way: the signed-in customer's errand, taken by provider-musa.
  const job = 'req-2';

  final flag = find.byTooltip(l10n.reportOrBlock);
  final messageBox = find.widgetWithText(TextField, l10n.chatInputHint);
  final notice = find.byKey(const ValueKey<String>('report.blocked'));

  Future<TestApp> signedIn(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
    double textScale = 1,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
      textScale: textScale,
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<void> choose(WidgetTester tester, UserReportReason reason) =>
      tapOn(tester, find.byKey(ValueKey<String>('report.${reason.wire}')));

  Future<void> send(WidgetTester tester) =>
      tapOn(tester, find.text(l10n.reportSend));

  testWidgets('a block closes the chat for writing, says why, and can be '
      'undone', (tester) async {
    final app = await signedIn(tester);
    await goTo(tester, app, AppRoutes.customerRequestChatPath(job));
    expect(messageBox, findsOneWidget);

    await tapOn(tester, flag);
    // Nothing goes to staff without a reason.
    await send(tester);
    expect(app.database.userReports, isEmpty);

    await choose(tester, UserReportReason.threatOrViolence);
    await enterInto(tester, l10n.reportDetailsLabel, 'He shouted at me.');
    await send(tester);

    final report = app.database.userReports.single;
    expect(report.userId, 'provider-musa');
    expect(report.requestId, job);
    expect(report.reason, UserReportReason.threatOrViolence);
    expect(report.details, 'He shouted at me.');
    expect(app.database.blocks, <(String, String)>{
      ('user-ada', 'provider-musa'),
    });
    expect(find.text(l10n.reportSentBlocked), findsOneWidget);
    expect(messageBox, findsNothing);
    expect(find.text(l10n.blockedByYou), findsOneWidget);
    expect(find.text(l10n.reportStillFinish), findsOneWidget);

    // Read from the server, so it is still closed on the next visit.
    await goTo(tester, app, AppRoutes.customerRequests);
    await goTo(tester, app, AppRoutes.customerRequestChatPath(job));
    expect(messageBox, findsNothing);

    // The toast stands over the foot of the page while it lasts.
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    await tapOn(tester, find.text(l10n.blockedUndo));
    expect(app.database.blocks, isEmpty);
    expect(messageBox, findsOneWidget);
    await app.dispose(tester);
  });

  for (final reason in <UserReportReason>[
    UserReportReason.underage,
    UserReportReason.childSafety,
  ]) {
    testWidgets('${reason.wire}: a report alone leaves the chat open', (
      tester,
    ) async {
      final app = await signedIn(tester);
      await goTo(tester, app, AppRoutes.customerRequestChatPath(job));
      await tapOn(tester, flag);
      await choose(tester, reason);
      await tapOn(tester, find.byKey(const ValueKey<String>('report.block')));
      await send(tester);
      expect(app.database.userReports.single.reason, reason);
      expect(app.database.blocks, isEmpty);
      expect(find.text(l10n.reportSent), findsOneWidget);
      expect(messageBox, findsOneWidget);
      await app.dispose(tester);
    });
  }

  testWidgets('a block that fails is said in the sheet, and trying again is '
      'one report', (tester) async {
    late _Safety safety;
    final app = await signedIn(
      tester,
      overrides: <Override>[
        safetyRepositoryProvider.overrideWith(
          (ref) => safety = _Safety(
            MockSafetyRepository(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.customerRequestChatPath(job));
    safety.blocksLeft = 0;
    await tapOn(tester, flag);
    await choose(tester, UserReportReason.harassment);
    await send(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(find.text(l10n.reportSend), findsOneWidget);

    safety.blocksLeft = null;
    await send(tester);
    expect(safety.reportKeys, hasLength(2));
    expect(safety.reportKeys.toSet(), hasLength(1));
    expect(app.database.userReports, hasLength(1));
    expect(app.database.blocks, hasLength(1));
    expect(notice, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets("the customer's page offers it once there is a provider", (
    tester,
  ) async {
    final app = await signedIn(tester);
    final open = app.database.requests.values.firstWhere(
      (r) => r.customerId == 'user-ada' && r.providerId == null,
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath(open.id));
    // The last thing on the page: the entry would stand right under it.
    await reveal(tester, find.text(l10n.detailCancel));
    expect(find.text(l10n.reportOrBlock), findsNothing);

    await goTo(tester, app, AppRoutes.customerRequestDetailPath(job));
    expect(find.text(l10n.detailCall), findsOneWidget);
    await tapOn(tester, find.text(l10n.reportOrBlock));
    await choose(tester, UserReportReason.scamOrMoneyRequest);
    await send(tester);
    expect(app.database.blocks, hasLength(1));
    await reveal(tester, notice);
    // Reading the old messages stays possible; ringing them does not.
    expect(find.text(l10n.detailCall), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('blocking a worker blocks the business that sent them', (
    tester,
  ) async {
    final app = await signedIn(tester);
    app.database.requests[job] = app.database.requests[job]!.copyWith(
      workerId: 'user-tunde',
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath(job));
    await tapOn(tester, find.text(l10n.reportOrBlock));
    await reveal(tester, find.text(l10n.reportBlockEffectBusiness));
    await choose(tester, UserReportReason.unsafeBehaviour);
    await send(tester);
    expect(app.database.userReports.single.userId, 'user-tunde');
    expect(app.database.blocks, <(String, String)>{
      ('user-ada', 'user-tunde'),
      ('user-ada', 'provider-musa'),
    });
    await tapOn(tester, find.text(l10n.blockedUndo));
    expect(app.database.blocks, isEmpty);
    await app.dispose(tester);
  });

  // Two people are blocked then, the worker and the business account, and the
  // pages go by the account. It was blocked first: when the other call failed
  // the switch was gone, the retry blocked nobody and the errand said "you
  // blocked this person" about a worker who could come again.
  testWidgets('a block that stops half way is not said to be done, and trying '
      'again finishes it', (tester) async {
    late _Safety safety;
    final app = await signedIn(
      tester,
      overrides: <Override>[
        safetyRepositoryProvider.overrideWith(
          (ref) => safety = _Safety(
            MockSafetyRepository(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ),
      ],
    );
    app.database.requests[job] = app.database.requests[job]!.copyWith(
      workerId: 'user-tunde',
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath(job));
    await tapOn(tester, find.text(l10n.reportOrBlock));
    await choose(tester, UserReportReason.unsafeBehaviour);

    safety.blocksLeft = 1;
    await send(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(app.database.blocks, hasLength(1));
    expect(find.byKey(const ValueKey<String>('report.block')), findsOneWidget);
    // The page behind the sheet, at the entry that opened it.
    expect(find.text(l10n.reportOrBlock), findsNWidgets(2));
    expect(notice, findsNothing);

    safety.blocksLeft = null;
    await send(tester);
    expect(app.database.blocks, <(String, String)>{
      ('user-ada', 'user-tunde'),
      ('user-ada', 'provider-musa'),
    });
    expect(app.database.userReports, hasLength(1));
    expect(find.text(l10n.reportSentBlocked), findsOneWidget);
    await reveal(tester, notice);
    await app.dispose(tester);
  });

  testWidgets('a worker sent after the business was blocked can be blocked '
      'too', (tester) async {
    final app = await signedIn(tester);
    app.database.blocks.add(('user-ada', 'provider-musa'));
    app.database.requests[job] = app.database.requests[job]!.copyWith(
      workerId: 'user-tunde',
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath(job));
    await reveal(tester, notice);
    final offered = find.byKey(const ValueKey<String>('report.block'));

    await tapOn(tester, find.text(l10n.reportOrBlock));
    expect(offered, findsOneWidget);
    await choose(tester, UserReportReason.unsafeBehaviour);
    await send(tester);
    expect(app.database.blocks, contains(('user-ada', 'user-tunde')));

    // Nobody is left to block.
    await tapOn(tester, find.text(l10n.reportOrBlock));
    expect(offered, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a worker a business sent can report the customer, and is not '
      'offered a block that would do nothing', (tester) async {
    final app = await signedIn(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    const handed = 'req-org-1';
    final customer = app.database.requests[handed]!.customerId;
    app.database.requests[handed] = app.database.requests[handed]!.copyWith(
      status: JobStatus.assigned,
      workerId: 'user-ada',
    );
    await goTo(tester, app, AppRoutes.providerJobChatPath(handed));
    expect(find.byTooltip(l10n.reportCustomer), findsOneWidget);
    expect(flag, findsNothing);

    await goTo(tester, app, AppRoutes.providerJobExecutionPath(handed));
    await tapOn(tester, find.text(l10n.reportCustomer));
    expect(find.byKey(const ValueKey<String>('report.block')), findsNothing);
    await choose(tester, UserReportReason.harassment);
    await send(tester);
    expect(app.database.userReports.single.userId, customer);
    expect(app.database.blocks, isEmpty);
    expect(find.text(l10n.reportSent), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a provider reports the customer from the job', (tester) async {
    final app = await signedIn(tester, textScale: 2);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    await tapOn(tester, find.text(l10n.reportOrBlock));
    await choose(tester, UserReportReason.other);
    await send(tester);
    expect(app.database.userReports.single.userId, 'user-chidi');
    expect(app.database.blocks, <(String, String)>{('user-ada', 'user-chidi')});
    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });
}
