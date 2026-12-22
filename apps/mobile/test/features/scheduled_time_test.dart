import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/create_request_page.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Ask Suskii with one errand gathered, and nothing else to say.
class _Concierge implements ConciergeRepository {
  _Concierge(this.draft);

  final ConciergeDraft draft;

  @override
  Future<ConciergeConversation> startConversation({
    required String idempotencyKey,
  }) async => ConciergeConversation(
    id: 'conv-1',
    createdAt: DateTime.now().toUtc(),
    language: 'en',
  );

  @override
  Stream<List<ConciergeMessage>> watchMessages(String conversationId) =>
      Stream<List<ConciergeMessage>>.value(<ConciergeMessage>[
        ConciergeMessage(
          id: 'm1',
          conversationId: conversationId,
          role: ConciergeRole.assistant,
          text: 'Here is your errand.',
          createdAt: DateTime.now().toUtc(),
          structuredDraft: draft,
          proposedAction: ConciergeProposedAction.handoffToForm,
        ),
      ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// C3: the hour a customer picked was stored late and shown to nobody.
void main() {
  // Ten in the morning on the phone's clock, held in UTC as the server
  // answers it. Three days off, so it is ahead whenever this runs.
  final day = DateTime.now().add(const Duration(days: 3));
  final local = DateTime(day.year, day.month, day.day, 10);
  final scheduled = local.toUtc();

  String words(WidgetTester tester) {
    final dates = MaterialLocalizations.of(
      tester.element(find.byType(Scaffold).first),
    );
    return '${dates.formatMediumDate(local)}, 10:00 AM';
  }

  Future<TestApp> signedIn(WidgetTester tester, {ConciergeDraft? draft}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        if (draft != null)
          conciergeRepositoryProvider.overrideWithValue(_Concierge(draft)),
      ],
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  void schedule(TestApp app, String id, {JobStatus? status}) {
    final request = app.database.requests[id]!;
    app.database.requests[id] = request.copyWith(
      scheduledAt: scheduled,
      status: status ?? request.status,
    );
  }

  testWidgets("the customer's page shows the hour", (tester) async {
    final app = await signedIn(tester);
    schedule(app, 'req-1');
    await go(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
    expect(find.text(words(tester), skipOffstage: false), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a provider sees the time before bidding, and on the job', (
    tester,
  ) async {
    final app = await signedIn(tester);
    schedule(app, 'req-feed-1');
    schedule(app, 'req-p1', status: JobStatus.assigned);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await go(tester, app, AppRoutes.providerFeed);
    final card = find.byWidgetPredicate(
      (w) => w is JobCard && w.job.id == 'req-feed-1',
    );
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(card);
    await settle(tester);
    expect(
      find.descendant(
        of: card,
        matching: find.text(l10n.jobScheduledFor(words(tester))),
      ),
      findsOneWidget,
    );

    await tester.tap(card);
    await settle(tester);
    // On the sheet the label and the time are a row of their own.
    expect(find.text(l10n.detailScheduledLabel), findsOneWidget);
    expect(find.text(words(tester)), findsOneWidget);

    Navigator.of(tester.element(find.text(l10n.offerComposerTitle))).pop();
    await settle(tester);
    await go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    expect(find.text(words(tester), skipOffstage: false), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Ask Suskii hands the time over to the form', (tester) async {
    final app = await signedIn(
      tester,
      draft: ConciergeDraft(
        isCustomCategory: false,
        missingSlots: const <String>[],
        categoryId: 'parcel_delivery',
        description: 'Take the parcel to the bus stop',
        pickup: const PlaceRef(label: 'Opebi Road'),
        scheduledAt: scheduled,
      ),
    );
    await go(tester, app, AppRoutes.customerConcierge);
    final openForm = find.byKey(
      const ValueKey<String>('concierge.action.form'),
    );
    await tester.scrollUntilVisible(
      openForm,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(openForm);
    await settle(tester);

    expect(find.byType(CreateRequestPage), findsOneWidget);
    final chip = find.byKey(const ValueKey<String>('create.when.schedule'));
    await tester.scrollUntilVisible(
      chip,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
    expect(
      find.descendant(of: chip, matching: find.text(words(tester))),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('a time that has passed is not handed over', (tester) async {
    final app = await signedIn(tester);
    unawaited(
      app.container
          .read(routerProvider)
          .push(
            Uri(
              path: AppRoutes.customerRequestsNew,
              queryParameters: <String, String>{
                'description': 'Take the parcel to the bus stop',
                'scheduledAt': DateTime.utc(2026, 1, 2, 9).toIso8601String(),
              },
            ).toString(),
          ),
    );
    await settle(tester);
    final now = find.byKey(const ValueKey<String>('create.when.now'));
    await tester.scrollUntilVisible(
      now,
      200,
      // The form's own list, not the last of its text fields.
      scrollable: find
          .descendant(
            of: find.byType(CreateRequestPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(tester.widget<ChoiceChip>(now).selected, isTrue);
    expect(find.byType(SErrorState), findsNothing);
    await app.dispose(tester);
  });
}
