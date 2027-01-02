import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/concierge_page.dart';
import 'package:suskii_mobile/features/customer/create_request_page.dart';
import 'package:suskii_mobile/features/customer/request_detail_page.dart';
import 'package:suskii_mobile/features/verification/customer_verification_page.dart';

import '../support/drive.dart';
import '../support/errand_line.dart';
import '../support/fake_google_map.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

const GeoPoint _home = GeoPoint(latitude: 6.5095, longitude: 3.3711);
const GeoPoint _lekki = GeoPoint(latitude: 6.45, longitude: 3.48);
const GeoPoint _dubai = GeoPoint(latitude: 25.08, longitude: 55.14);

ConciergeDraft _errand({
  String description = 'Two candles',
  DateTime? scheduledAt,
  String? requestId,
}) => ConciergeDraft(
  isCustomCategory: false,
  missingSlots: const <String>[],
  requestId: requestId,
  categoryId: 'errands_delivery',
  description: description,
  pickup: const PlaceRef(label: 'Yaba market'),
  scheduledAt: scheduledAt,
);

/// Ask Suskii, whose every answer brings a card: to post what it has gathered,
/// unless another one is asked for.
class _AskSuskii implements ConciergeRepository {
  final List<ConciergeMessage> _said = <ConciergeMessage>[];
  final StreamController<void> _more = StreamController<void>.broadcast();

  void answer(
    ConciergeDraft? draft, {
    ConciergeProposedAction action = ConciergeProposedAction.showPublishCard,
    String? target,
  }) {
    _said.add(
      ConciergeMessage(
        id: 'm${_said.length + 1}',
        conversationId: 'conv-1',
        role: ConciergeRole.assistant,
        text: 'Here is your errand.',
        createdAt: DateTime.now().toUtc(),
        structuredDraft: draft,
        proposedAction: action,
        actionTarget: target,
      ),
    );
    _more.add(null);
  }

  @override
  Future<ConciergeConversation> startConversation({
    required String idempotencyKey,
  }) async => ConciergeConversation(
    id: 'conv-1',
    createdAt: DateTime.now().toUtc(),
    language: 'en',
  );

  @override
  Stream<List<ConciergeMessage>> watchMessages(String conversationId) async* {
    yield List<ConciergeMessage>.of(_said);
    yield* _more.stream.map((_) => List<ConciergeMessage>.of(_said));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final Finder _post = find.byKey(const ValueKey<String>('concierge.publish'));
final Finder _map = find.byType(gm.GoogleMap);

/// A conversation with Ask Suskii posts one errand, the one on the card,
/// whatever went wrong with the taps before. Every answer brings another card.
void main() {
  Future<(TestApp, _AskSuskii, ErrandLine, FakeGoogleMap)> openConversation(
    WidgetTester tester,
    ConciergeDraft draft,
  ) async {
    final map = FakeGoogleMap(tester);
    final suskii = _AskSuskii()..answer(draft);
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        errandLineOverride,
        appConfigProvider.overrideWithValue(mapsConfig),
        conciergeRepositoryProvider.overrideWithValue(suskii),
        homePlaceProvider.overrideWith(
          (ref) async => const HomePlace(
            id: 'home',
            label: '4 Allen Avenue, Ikeja',
            point: _home,
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await goTo(tester, app, AppRoutes.customerConcierge);
    await settle(tester);
    return (app, suskii, errandLineOf(app), map);
  }

  Future<void> answer(
    WidgetTester tester,
    _AskSuskii suskii,
    ConciergeDraft draft,
  ) async {
    suskii.answer(draft);
    await settle(tester);
  }

  Future<void> press(WidgetTester tester, [Finder? button]) =>
      tapOn(tester, button ?? _post);

  Future<void> movePin(
    WidgetTester tester,
    FakeGoogleMap map,
    GeoPoint point,
  ) async {
    await map.dragTo(point);
    // Until its address has come, a tap waits for it.
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
  }

  /// [request]'s page is open, and Back leads to the conversation.
  Future<void> expectPageOf(
    WidgetTester tester,
    TestApp app,
    JobRequest request,
  ) async {
    expect(
      tester.widget<RequestDetailPage>(find.byType(RequestDetailPage)).jobId,
      request.id,
    );
    app.container.read(routerProvider).pop();
    await settle(tester);
    expect(find.byType(ConciergePage), findsOneWidget);
    expect(find.byType(RequestDetailPage), findsNothing);
  }

  for (final (String name, void Function(TestApp, ErrandLine) breaks)
      in <(String, void Function(TestApp, ErrandLine))>[
        (
          'written, and the answer lost',
          (app, line) => app.behavior.answersLost = true,
        ),
        (
          'posted, and the answer lost',
          (_, line) => line.loseAnswer = 'publish',
        ),
        ('never posted', (_, line) => line.lose = 'publish'),
      ]) {
    testWidgets('$name: pressed again it is the same errand, posted once', (
      tester,
    ) async {
      final (app, _, line, _) = await openConversation(tester, _errand());
      breaks(app, line);
      await press(tester);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      app.behavior.answersLost = false;

      await press(tester);
      expect(line.written, hasLength(1));
      expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
      await expectPageOf(tester, app, line.written.single);
      await app.dispose(tester);
    });

    testWidgets('$name: with the pin moved it is posted where the pin is, and '
        'nothing else is left', (tester) async {
      final (app, _, line, map) = await openConversation(tester, _errand());
      breaks(app, line);
      await press(tester);
      app.behavior.answersLost = false;

      await movePin(tester, map, _lekki);
      await press(tester);
      expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
      expect(line.written.first.pickup.point, _home);
      expect(line.written.last.pickup.point, _lekki);
      await expectPageOf(tester, app, line.written.last);
      await app.dispose(tester);
    });

    testWidgets('$name: corrected by Ask Suskii it comes with another card, '
        'and that one leaves nothing of the first behind', (tester) async {
      final (app, suskii, line, _) = await openConversation(tester, _errand());
      breaks(app, line);
      await press(tester);
      app.behavior.answersLost = false;

      await answer(tester, suskii, _errand(description: 'Four candles'));
      await press(tester);
      expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
      await expectPageOf(tester, app, line.written.last);
      await app.dispose(tester);
    });
  }

  testWidgets('with a time the old one is cancelled before the new one is '
      'written', (tester) async {
    final at = DateTime.now().toUtc().add(const Duration(days: 3));
    final (app, suskii, line, _) = await openConversation(
      tester,
      _errand(scheduledAt: at),
    );
    line.lose = 'publish';
    await press(tester);
    expect(line.takeCalls(), <String>['create', 'publish']);

    await answer(
      tester,
      suskii,
      _errand(description: 'Four candles', scheduledAt: at),
    );
    await press(tester);
    expect(line.takeCalls(), <String>['cancel', 'create', 'publish']);
    expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
    await app.dispose(tester);
  });

  // The server would refuse the new one, and by then the old one is gone.
  testWidgets('a time that has passed on the open card, or is too far ahead, '
      'is not sent, and the errand that is live stays', (tester) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    line.loseAnswer = 'publish';
    await press(tester);
    line.takeCalls();

    final now = DateTime.now().toUtc();
    for (final (at, words) in <(DateTime, String)>[
      (now.subtract(const Duration(minutes: 5)), l10n.createSchedulePast),
      (now.add(const Duration(days: 95)), l10n.errInvalidInput),
    ]) {
      await answer(tester, suskii, _errand(scheduledAt: at));
      await press(tester);
      expect(find.text(words), findsOneWidget);
      expect(line.takeCalls(), isEmpty);
      expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    }

    await answer(
      tester,
      suskii,
      _errand(scheduledAt: now.add(const Duration(days: 1))),
    );
    await press(tester);
    expect(line.open, hasLength(1));
    expect(line.written.last.scheduledAt, isNotNull);
    await app.dispose(tester);
  });

  testWidgets('a time that has passed while the phone slept is not sent, and '
      'the errand that is live stays', (tester) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    line.loseAnswer = 'publish';
    await press(tester);
    line.takeCalls();

    await answer(
      tester,
      suskii,
      _errand(scheduledAt: clock.now().toUtc().add(const Duration(hours: 1))),
    );
    await sleep(tester, const Duration(hours: 2));
    await press(tester);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expect(line.takeCalls(), isEmpty);
    expect(find.text(l10n.createSchedulePast), findsOneWidget);
    await app.dispose(tester);
  });

  // It is written and only has to be posted, or its time has posted it.
  testWidgets('an errand that is written is posted although its time has come '
      'on the open card', (tester) async {
    final at = DateTime.now().toUtc().add(const Duration(hours: 1));
    final (app, _, line, _) = await openConversation(
      tester,
      _errand(scheduledAt: at),
    );
    line.loseAnswer = 'publish';
    await press(tester);
    app.container
        .read(serverClockProvider)
        .sync(at.add(const Duration(minutes: 1)));
    await press(tester);
    expect(line.written, hasLength(1));
    await expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('an errand a provider has answered to stays, and the next one '
      'stands beside it', (tester) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    line.loseAnswer = 'publish';
    await press(tester);
    final first = line.written.single;
    app.database.requests[first.id] = first.copyWith(
      status: JobStatus.negotiating,
    );

    await answer(tester, suskii, _errand(description: 'Mend the kitchen tap'));
    await press(tester);
    expect(line.open, <Object>[
      (JobStatus.negotiating, 'Two candles'),
      (JobStatus.published, 'Mend the kitchen tap'),
    ]);
    await app.dispose(tester);
  });

  // That page opens over the conversation, which goes on underneath.
  Future<void> openOwnPage(
    WidgetTester tester,
    _AskSuskii suskii,
    JobRequest errand, {
    String by = 'request',
  }) async {
    if (by == 'request') {
      suskii.answer(
        null,
        action: ConciergeProposedAction.openRequest,
        target: errand.id,
      );
    } else {
      suskii.answer(
        _errand(requestId: errand.id),
        action: ConciergeProposedAction.showOfferComparison,
      );
    }
    await settle(tester);
    await press(tester, find.byKey(ValueKey<String>('concierge.action.$by')));
    expect(find.byType(RequestDetailPage), findsOneWidget);
  }

  for (final (
        String name,
        void Function(TestApp, ErrandLine) breaks,
        bool postedThere,
        String by,
      )
      in <(String, void Function(TestApp, ErrandLine), bool, String)>[
        (
          'written with its answer lost, and posted on its own page',
          (app, line) => app.behavior.answersLost = true,
          true,
          'request',
        ),
        (
          'never posted, and then posted on its own page',
          (_, line) => line.lose = 'publish',
          true,
          'request',
        ),
        (
          'posted with the answer lost, and seen live on its own page',
          (_, line) => line.loseAnswer = 'publish',
          false,
          'request',
        ),
        (
          'posted with the answer lost, and seen live where its offers are',
          (_, line) => line.loseAnswer = 'publish',
          false,
          'offers',
        ),
      ]) {
    testWidgets('$name: an errand stays when the next card posts another '
        'one', (tester) async {
      final (app, suskii, line, _) = await openConversation(tester, _errand());
      breaks(app, line);
      await press(tester);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      app.behavior.answersLost = false;

      final first = line.written.single;
      await openOwnPage(tester, suskii, first, by: by);
      if (postedThere) {
        await press(
          tester,
          find.widgetWithText(SButton, l10n.detailPublishDraft),
        );
      }
      await expectPageOf(tester, app, first);

      await answer(
        tester,
        suskii,
        _errand(description: 'Mend the kitchen tap'),
      );
      // No provider has answered, which would be reason enough.
      expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
      await press(tester);
      expect(line.open, <Object>[
        (JobStatus.published, 'Two candles'),
        (JobStatus.published, 'Mend the kitchen tap'),
      ]);
      await expectPageOf(tester, app, line.written.last);
      await app.dispose(tester);
    });
  }

  // With a time it would post itself, and without one it would stay behind.
  testWidgets('a draft that was only looked at on its own page is replaced '
      'like any other', (tester) async {
    for (final scheduledAt in <DateTime?>[
      null,
      DateTime.now().toUtc().add(const Duration(days: 3)),
    ]) {
      final (app, suskii, line, _) = await openConversation(
        tester,
        _errand(scheduledAt: scheduledAt),
      );
      line.lose = 'publish';
      await press(tester);
      final first = line.written.single;
      await openOwnPage(tester, suskii, first);
      await expectPageOf(tester, app, first);

      await answer(
        tester,
        suskii,
        _errand(description: 'Four candles', scheduledAt: scheduledAt),
      );
      await press(tester);
      expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
      await app.dispose(tester);
    }
  });

  testWidgets('refused by the community rules, the next card posts the '
      'corrected errand alone', (tester) async {
    final (app, suskii, line, _) = await openConversation(
      tester,
      _errand(description: 'Two fireworks'),
    );
    await press(tester);
    expect(find.text(l10n.errContentNotAllowed), findsOneWidget);
    await answer(tester, suskii, _errand());
    await press(tester);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await app.dispose(tester);
  });

  testWidgets("at the day's limit the errand that is live stays live", (
    tester,
  ) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    line.loseAnswer = 'publish';
    await press(tester);
    line.full = true;
    await answer(tester, suskii, _errand(description: 'Four candles'));
    await press(tester);
    expect(find.text(l10n.errOtpRateLimited), findsOneWidget);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await app.dispose(tester);
  });

  // By this the server knows that its pin cannot be moved any more, and looks
  // at the place before the errand is written (20261231110000).
  testWidgets('every try goes out as an errand of Ask Suskii', (tester) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    line.loseAnswer = 'create';
    await press(tester);
    await press(tester);
    await answer(tester, suskii, _errand(description: 'Four candles'));
    app.container.read(routerProvider).go(AppRoutes.customerConcierge);
    await settle(tester);
    await press(tester);
    expect(line.asked, hasLength(3));
    expect(line.asked.map((input) => input.viaAskSuskii), everyElement(isTrue));
    await app.dispose(tester);
  });

  testWidgets('with the pin in another country it says so and nothing is '
      'written, and with the pin moved it is posted', (tester) async {
    final (app, _, line, map) = await openConversation(tester, _errand());
    await movePin(tester, map, _dubai);
    await press(tester);
    expect(find.text(l10n.errPlaceOutsideCountry), findsOneWidget);
    expect(line.takeCalls(), <String>['create']);
    expect(line.written, isEmpty);

    await movePin(tester, map, _lekki);
    await press(tester);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expect(line.written.single.pickup.point, _lekki);
    await expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('the identity check comes first: the card opens it, and after it '
      'the same errand is posted', (tester) async {
    final (app, _, line, _) = await openConversation(tester, _errand());
    final me = app.database.users[app.behavior.currentUserId]!;
    app.behavior.customerVerificationRequired = true;
    app.database.users[me.id] = me.copyWith(
      customerVerification: VerificationStatus.unverified,
    );
    await press(tester);
    expect(find.byType(CustomerVerificationPage), findsOneWidget);
    app.database.users[me.id] = me;
    app.container.read(routerProvider).pop();
    await settle(tester);

    await press(tester);
    expect(line.written, hasLength(1));
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('pressed twice in one moment it is one tap, and one page '
      'opens', (tester) async {
    final (app, _, line, _) = await openConversation(tester, _errand());
    await reveal(tester, _post);
    await tester.tap(_post);
    await tester.tap(_post);
    await settle(tester);
    expect(line.takeCalls(), <String>['create', 'publish']);
    await expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('posted, it is over: the card opens its page, and the next card '
      'posts another errand', (tester) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    await press(tester);
    await expectPageOf(tester, app, line.written.single);
    expect(find.text(l10n.conciergeViewRequest), findsOneWidget);
    await press(tester);
    await expectPageOf(tester, app, line.written.single);

    await answer(tester, suskii, _errand(description: 'Four candles'));
    await press(tester);
    expect(line.open, <Object>[
      (JobStatus.published, 'Two candles'),
      (JobStatus.published, 'Four candles'),
    ]);
    await app.dispose(tester);
  });

  // The errand goes where the pin was at the tap. And were the next card's
  // button on, that tap would end after this one: the newer errand lost, or
  // both posted.
  testWidgets(
    'while a tap is on its way the map rests and no card has a button '
    'that works, and after a failure everything does',
    (tester) async {
      final (app, suskii, line, map) = await openConversation(
        tester,
        _errand(),
      );
      Future<void> beat() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      bool on(Finder button) => switch (tester.widget(button)) {
        SButton(:final onPressed) => onPressed != null,
        TextButton(:final onPressed) => onPressed != null,
        _ => throw StateError('$button is no button'),
      };
      final search = find.byKey(const ValueKey<String>('map.search'));
      final openForm = find.byKey(const ValueKey<String>('concierge.openForm'));
      final useForm = find.widgetWithText(TextButton, l10n.conciergeUseForm);
      await tester.ensureVisible(search);
      await settle(tester);
      expect(search.hitTestable(), findsOneWidget);
      await tester.ensureVisible(_map);
      await settle(tester);
      expect(_map.hitTestable(), findsOneWidget);

      final reply = line.slow = Completer<void>();
      line.loseAnswer = 'create';
      await tester.ensureVisible(_post);
      await settle(tester);
      await tester.tap(_post);
      await beat();
      // Ask Suskii brings the next card meanwhile.
      suskii.answer(_errand(description: 'Four candles'));
      await beat();
      for (final button in <Finder>[_post, openForm, useForm]) {
        expect(on(button), isFalse, reason: '$button');
      }
      for (final part in <Finder>[search, _map]) {
        await tester.ensureVisible(part);
        await beat();
        expect(part.hitTestable(), findsNothing, reason: '$part');
      }
      expect(line.takeCalls(), <String>['create']);

      reply.complete();
      line.slow = null;
      await settle(tester);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      for (final button in <Finder>[_post, openForm, useForm]) {
        expect(on(button), isTrue, reason: '$button');
      }
      await movePin(tester, map, _lekki);
      await press(tester);
      expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
      expect(line.written.last.pickup.point, _lekki);
      expect(find.byType(CreateRequestPage), findsNothing);
      await app.dispose(tester);
    },
  );

  // Nothing writes errands for Ask Suskii today; a card that names one only
  // posts it.
  testWidgets('a card that names a written errand posts that one, once', (
    tester,
  ) async {
    final (app, suskii, line, _) = await openConversation(tester, _errand());
    final saved = await app.run(
      tester,
      () => line.createRequest(
        const CreateRequestInput(
          categoryId: 'errands_delivery',
          description: 'Two candles',
          pickup: PlaceRef(label: 'Yaba market', point: _home),
        ),
        idempotencyKey: 'the key of the one',
      ),
    );
    line.takeCalls();
    await answer(tester, suskii, _errand(requestId: saved.id));
    expect(_map, findsNothing);
    for (var i = 0; i < 2; i++) {
      line.loseAnswer = i == 0 ? 'publish' : null;
      await press(tester);
    }
    expect(line.sent.toSet(), hasLength(1));
    expect(line.sent, hasLength(2));
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await expectPageOf(tester, app, saved);
    await app.dispose(tester);
  });
}
