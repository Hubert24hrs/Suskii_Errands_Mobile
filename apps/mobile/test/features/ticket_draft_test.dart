import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/support_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Opens the ticket and then loses the answer, once.
class _Support extends MockSupportRepository {
  _Support(super.db, super.behavior);

  bool dropNext = false;

  @override
  Future<SupportTicket> createTicket({
    required String subject,
    required String body,
    required String idempotencyKey,
  }) async {
    final ticket = await super.createTicket(
      subject: subject,
      body: body,
      idempotencyKey: idempotencyKey,
    );
    if (dropNext) {
      dropNext = false;
      throw const AppError(ErrorCodes.network);
    }
    return ticket;
  }
}

/// C1, the app's half: asking for help is where words must not be lost.
void main() {
  late _Support support;

  Future<TestApp> start(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        supportRepositoryProvider.overrideWith(
          (ref) => support = _Support(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await goTo(tester, app, AppRoutes.customerSupport);
    return app;
  }

  final sheet = find.byType(NewTicketSheet);

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byType(FloatingActionButton));
    await settle(tester);
    expect(sheet, findsOneWidget);
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tapAt(const Offset(20, 20));
    await settle(tester);
    expect(sheet, findsNothing);
  }

  Future<void> send(WidgetTester tester) => tapOn(
    tester,
    find.descendant(
      of: sheet,
      matching: find.widgetWithText(SButton, l10n.supportCreateCta),
    ),
  );

  String typed(WidgetTester tester, int field) => tester
      .widget<TextField>(
        find.descendant(of: sheet, matching: find.byType(TextField)).at(field),
      )
      .controller!
      .text;

  Iterable<SupportTicket> opened(TestApp app, String body) => app
      .database
      .tickets
      .values
      .where((SupportTicket t) => t.messages.first.body == body);

  testWidgets('a ticket that was not sent is there again, and opens once', (
    tester,
  ) async {
    final app = await start(tester);
    await openSheet(tester);
    await enterInto(tester, l10n.supportSubjectHint, 'My parcel is late');
    await enterInto(tester, l10n.supportBodyHint, 'It was due this morning.');
    support.dropNext = true;
    await send(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);

    await closeSheet(tester);
    await openSheet(tester);
    expect(typed(tester, 0), 'My parcel is late');
    expect(typed(tester, 1), 'It was due this morning.');

    // The first one did arrive: the same key answers with that ticket.
    await send(tester);
    expect(sheet, findsNothing);
    expect(opened(app, 'It was due this morning.'), hasLength(1));

    // Sent, it is over: the next ticket starts empty.
    await openSheet(tester);
    expect(typed(tester, 0), isEmpty);
    expect(typed(tester, 1), isEmpty);
    await app.dispose(tester);
  });

  testWidgets('the subject stops at what the server takes', (tester) async {
    final app = await start(tester);
    await openSheet(tester);
    await enterInto(tester, l10n.supportSubjectHint, 's' * 130);
    await enterInto(tester, l10n.supportBodyHint, 'A long subject.');
    expect(typed(tester, 0), hasLength(supportSubjectMax));
    await send(tester);
    expect(
      opened(app, 'A long subject.').single.subject,
      hasLength(supportSubjectMax),
    );
    await app.dispose(tester);
  });

  testWidgets('a blank field is answered, not ignored', (tester) async {
    final app = await start(tester);
    await openSheet(tester);
    await enterInto(tester, l10n.supportSubjectHint, 'My parcel is late');
    await send(tester);
    expect(find.text(l10n.supportMissing), findsOneWidget);
    await enterInto(tester, l10n.supportBodyHint, 'Since this morning.');
    expect(find.text(l10n.supportMissing), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the words end with the session', (tester) async {
    final app = await start(tester);
    await openSheet(tester);
    await enterInto(tester, l10n.supportSubjectHint, 'My parcel is late');
    expect(app.container.read(ticketDraftProvider).subject, isNotEmpty);
    await app.run(
      tester,
      () => app.container.read(authRepositoryProvider).signOut(),
    );
    expect(app.container.read(ticketDraftProvider).subject, isEmpty);
    await app.dispose(tester);
  });
}
