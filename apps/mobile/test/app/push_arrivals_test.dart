import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/push_notifications.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/provider/provider_kyc_page.dart';

import '../support/harness.dart';
import '../support/kyc.dart';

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

  group('an answer about the ID', () {
    final approved =
        '${l10n.notifKycApprovedTitle}. ${l10n.notifKycApprovedBody}';
    final rejected =
        '${l10n.notifKycRejectedTitle}. ${l10n.notifKycRejectedBody}';

    /// As `decide_kyc_step` sends it, for one half of the ID.
    Future<void> answer(
      WidgetTester tester,
      TestApp app, {
      required bool good,
    }) async {
      app.container.read(_arrive)(<String, String>{
        'notification_id': '7',
        'kind': 'system',
        'title_key': good ? 'notifKycApprovedTitle' : 'notifKycRejectedTitle',
        'deep_link': '/verify',
      });
      await settle(tester);
    }

    Future<void> standing(
      WidgetTester tester,
      TestApp app,
      VerificationStatus status,
    ) async {
      final me = app.behavior.currentUserId;
      app.database.users[me] = app.database.users[me]!.copyWith(
        providerVerification: status,
      );
      await settle(tester);
    }

    testWidgets('refused: it says so, and leads to the ID in either mode', (
      tester,
    ) async {
      final app = await open(tester);
      for (final (UserMode where, String page) in <(UserMode, String)>[
        (UserMode.customer, AppRoutes.customerHome),
        (UserMode.provider, AppRoutes.providerFeed),
      ]) {
        if (mode(app) != where) {
          await app.run(
            tester,
            () => app.container
                .read(modeControllerProvider.notifier)
                .switchMode(where),
          );
        }
        await go(tester, app, page);
        await answer(tester, app, good: false);
        expect(find.text(rejected), findsOneWidget, reason: where.name);
        await tester.tap(find.text(l10n.pushNoticeOpen));
        await settle(tester);
        expect(path(app), AppRoutes.providerKyc, reason: where.name);
        expect(find.byType(ProviderKycPage), findsOneWidget);
        expect(mode(app), where);
      }
      await app.dispose(tester);
    });

    testWidgets('approved: only once the person may really take errands', (
      tester,
    ) async {
      final app = await open(tester);
      await standing(tester, app, VerificationStatus.inReview);
      app.container
        ..invalidate(authStateProvider)
        ..invalidate(bootstrapProvider);
      await settle(tester);

      // The number was looked at, the photo not yet.
      await answer(tester, app, good: true);
      expect(find.text(approved), findsNothing);
      expect(find.text(l10n.pushOther), findsNothing);

      await standing(tester, app, VerificationStatus.verified);
      await answer(tester, app, good: true);
      expect(find.text(approved), findsOneWidget);
      await tester.tap(find.text(l10n.pushNoticeOpen));
      await settle(tester);
      expect(path(app), AppRoutes.providerKyc);
      await app.dispose(tester);
    });

    testWidgets('an approval taken back: said, and Profile does not go on '
        'saying "Verified"', (tester) async {
      final app = await open(tester);
      await go(tester, app, AppRoutes.customerProfile);
      expect(find.text(l10n.modeSwitchToProvider), findsOneWidget);
      expect(statusOnProfile('Verified'), findsOneWidget);
      await standing(tester, app, VerificationStatus.rejected);
      expect(statusOnProfile('Verified'), findsOneWidget);
      await answer(tester, app, good: false);
      expect(find.text(rejected), findsOneWidget);
      expect(statusOnProfile('Rejected'), findsOneWidget);
      expect(find.text(l10n.modeSwitchToProvider), findsNothing);
      expect(find.text(l10n.modeProviderLocked), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('said at once, also where nobody can be asked', (tester) async {
      final app = await open(tester);
      app.behavior.latency = const Duration(minutes: 1);
      app.container.read(_arrive)(const <String, String>{
        'kind': 'system',
        'title_key': 'notifKycRejectedTitle',
        'deep_link': '/verify',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(rejected), findsOneWidget);
      app.behavior.latency = Duration.zero;
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      await app.dispose(tester);
    });

    for (final String page in <String>[
      AppRoutes.providerKyc,
      // The sign up path, where a form may be open over it.
      '${AppRoutes.providerKyc}?firstRun=1',
    ]) {
      testWidgets('nothing is said on the page of the ID ($page)', (
        tester,
      ) async {
        final app = await open(tester);
        await go(tester, app, page);
        await answer(tester, app, good: false);
        await answer(tester, app, good: true);
        expect(find.text(rejected), findsNothing);
        expect(find.text(approved), findsNothing);
        await app.dispose(tester);
      });
    }
  });

  test('the words come from the kind, and from the title for some', () {
    String said(String kind, [String title = '']) =>
        pushNoticeText(l10n, {'kind': kind, 'title_key': title});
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
    // Neither names the kind of ID, a number or a person.
    expect(
      said('system', 'notifKycApprovedTitle'),
      'Your ID is verified. You can now take errands near you.',
    );
    expect(
      said('system', 'notifKycRejectedTitle'),
      'Your ID was not accepted. See the reason and send it again.',
    );
    // One this build does not know yet.
    expect(said('something_new', 'notification.new.title'), l10n.pushOther);
  });
}
