import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

const _job = '6f1c2a9e-1b2c-4d3e-8f90-123456789abc';

final _arrive = Provider<void Function(Map<String, String>)>(
  (ref) =>
      (data) => announcePush(ref, data),
);

/// Android shows nothing for a push that comes while the app is open, so an
/// offer on somebody's errand, a message or a missed call went unsaid until
/// they happened to look.
void main() {
  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;
  UserMode mode(TestApp app) => app.container.read(modeControllerProvider);

  Future<TestApp> open(WidgetTester tester) async {
    final app = await TestApp.pump(tester);
    final db = app.database;
    db.requests[_job] = db.requests['req-2']!.copyWith(id: _job);
    db.chats[_job] = <ChatMessage>[
      for (final ChatMessage m in db.chats['req-2']!) m.copyWith(jobId: _job),
    ];
    final me = app.behavior.currentUserId;
    db.users[me] = db.users[me]!.copyWith(
      providerVerification: VerificationStatus.verified,
    );
    await signInThroughUi(tester);
    expect(path(app), AppRoutes.customerHome);
    return app;
  }

  Future<void> arrive(
    WidgetTester tester,
    TestApp app,
    String kind, {
    String? link,
    String title = '',
  }) async {
    app.container.read(_arrive)(<String, String>{
      'kind': kind,
      'title_key': title,
      'request_id': _job,
      'deep_link': ?link,
    });
    await settle(tester);
  }

  Future<void> go(WidgetTester tester, TestApp app, String page) async {
    app.container.read(routerProvider).go(page);
    await settle(tester);
  }

  testWidgets('an offer is said where the customer is, with the way there', (
    tester,
  ) async {
    final app = await open(tester);
    await arrive(tester, app, 'offer_received', link: '/requests/$_job/offers');
    expect(find.text(l10n.pushOfferReceived), findsOneWidget);
    await tester.tap(find.text(l10n.pushNoticeOpen));
    await settle(tester);
    expect(path(app), AppRoutes.customerRequestDetailPath(_job));
    await app.dispose(tester);
  });

  testWidgets('it goes away by itself', (tester) async {
    final app = await open(tester);
    await arrive(tester, app, 'offer_received', link: '/requests/$_job/offers');
    await tester.pump(const Duration(seconds: 8));
    await settle(tester);
    expect(find.text(l10n.pushOfferReceived), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('nothing is said on the page it is about', (tester) async {
    final app = await open(tester);
    await go(tester, app, AppRoutes.customerRequestDetailPath(_job));
    await arrive(tester, app, 'offer_received', link: '/requests/$_job/offers');
    expect(find.text(l10n.pushOfferReceived), findsNothing);
    // A message is about another page: the chat.
    await arrive(tester, app, 'chat_message', link: '/chat/$_job');
    expect(find.text(l10n.pushChatMessage), findsOneWidget);
    await tester.tap(find.text(l10n.pushNoticeOpen));
    await settle(tester);
    expect(path(app), AppRoutes.customerRequestChatPath(_job));
    await arrive(tester, app, 'chat_message', link: '/chat/$_job');
    expect(find.text(l10n.pushChatMessage), findsNothing);
    await app.dispose(tester);
  });

  testWidgets("one's own errand opens from provider mode as well", (
    tester,
  ) async {
    final app = await open(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await go(tester, app, AppRoutes.providerFeed);
    await arrive(tester, app, 'offer_received', link: '/requests/$_job/offers');
    await tester.tap(find.text(l10n.pushNoticeOpen));
    await settle(tester);
    expect(mode(app), UserMode.customer);
    expect(path(app), AppRoutes.customerRequestDetailPath(_job));
    await app.dispose(tester);
  });

  testWidgets('what opens nothing is said without a button', (tester) async {
    final app = await open(tester);
    await arrive(tester, app, 'offer_expired');
    expect(find.text(l10n.pushOfferLost), findsOneWidget);
    expect(find.text(l10n.pushNoticeOpen), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('nothing is said to somebody who is not signed in', (
    tester,
  ) async {
    final app = await TestApp.pump(tester);
    await settle(tester);
    await arrive(tester, app, 'offer_received', link: '/requests/$_job/offers');
    expect(find.text(l10n.pushOfferReceived), findsNothing);
    await app.dispose(tester);
  });

  test('the words come from the kind, and from the title for three', () {
    String said(String kind, [String title = '']) =>
        pushNoticeText(l10n, {'kind': kind, 'title_key': title});
    expect(said('request_matched'), l10n.pushNewErrand);
    expect(said('job_assigned'), l10n.pushJobAssigned);
    expect(said('call_missed'), l10n.pushCallMissed);
    expect(
      said('system', 'notification.request.expired.title'),
      l10n.pushErrandClosed,
    );
    expect(
      said('system', 'notification.request.scheduled_failed.title'),
      l10n.pushErrandNotPublished,
    );
    expect(
      said('system', 'notification.payout.delayed.title'),
      l10n.pushPayoutDelayed,
    );
    expect(
      said('meet_match', 'notification.meet.match.title'),
      l10n.notifMeetMatchTitle,
    );
    // One this build does not know yet.
    expect(said('something_new', 'notification.new.title'), l10n.pushOther);
  });
}
