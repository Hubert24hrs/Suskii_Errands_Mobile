import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/create_request_page.dart';
import 'package:suskii_mobile/features/customer/request_detail_page.dart';
import 'package:suskii_mobile/features/verification/customer_verification_page.dart';

import '../support/drive.dart';
import '../support/errand_line.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

const HomePlace _home = HomePlace(
  id: 'home',
  label: 'Opebi Road',
  point: GeoPoint(latitude: 6.6, longitude: 3.35),
);

/// A phone that is not at the customer's home.
class _Phone implements DeviceLocation {
  const _Phone();

  static const GeoPoint point = GeoPoint(latitude: 6.47, longitude: 3.56);

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(point);

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Finder _button(String label) =>
    find.byWidgetPredicate((Widget w) => w is SButton && w.label == label);
final Finder _post = _button(l10n.createPublish);
final Finder _save = find.widgetWithText(TextButton, l10n.createSaveDraft);
Finder _key(String name) => find.byKey(ValueKey<String>(name));

/// The request form posts one errand, the one on it, whatever went wrong with
/// the taps before.
void main() {
  /// The form, opened from the home page with an errand ready to post.
  Future<(TestApp, ErrandLine)> openForm(
    WidgetTester tester, {
    String description = 'Two candles',
    DateTime? scheduledAt,
    HomePlace home = _home,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        errandLineOverride,
        deviceLocationProvider.overrideWithValue(const _Phone()),
        homePlaceProvider.overrideWith((ref) async => home),
      ],
    );
    await signInThroughUi(tester);
    unawaited(
      app.container
          .read(routerProvider)
          .push(
            Uri(
              path: AppRoutes.customerRequestsNew,
              queryParameters: <String, String>{
                'categoryId': 'errands_delivery',
                'description': description,
                if (scheduledAt != null)
                  'scheduledAt': scheduledAt.toUtc().toIso8601String(),
              },
            ).toString(),
          ),
    );
    await settle(tester);
    return (app, errandLineOf(app));
  }

  Future<void> press(WidgetTester tester, Finder button) async {
    await tester.tap(button);
    await settle(tester);
  }

  /// The form is gone, and [request]'s page stands in its place.
  void expectPageOf(WidgetTester tester, TestApp app, JobRequest request) {
    expect(
      tester
          .widget<RequestDetailPage>(
            find.byType(RequestDetailPage, skipOffstage: false),
          )
          .jobId,
      request.id,
    );
    expect(find.byType(CreateRequestPage, skipOffstage: false), findsNothing);
    app.container.read(routerProvider).pop();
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
      final (app, line) = await openForm(tester);
      breaks(app, line);
      await press(tester, _post);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(find.byType(CreateRequestPage), findsOneWidget);
      app.behavior.answersLost = false;

      await press(tester, _post);
      expect(line.written, hasLength(1));
      expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
      expectPageOf(tester, app, line.written.single);
      await app.dispose(tester);
    });

    testWidgets('$name: corrected, what is on the form is posted and nothing '
        'else is left', (tester) async {
      final (app, line) = await openForm(tester);
      breaks(app, line);
      await press(tester, _post);
      app.behavior.answersLost = false;

      await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
      await tapOn(tester, _key('map.useMyLocation'));
      await press(tester, _post);
      expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
      expect(line.written.last.pickup.point, _Phone.point);
      expectPageOf(tester, app, line.written.last);
      await app.dispose(tester);
    });
  }

  testWidgets('refused by the community rules, the corrected words are posted '
      'and not the refused ones', (tester) async {
    final (app, line) = await openForm(tester, description: 'Two fireworks');
    await press(tester, _post);
    expect(find.text(l10n.errContentNotAllowed), findsWidgets);

    await enterInto(tester, l10n.createDescriptionLabel, 'Two candles');
    await press(tester, _post);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expectPageOf(tester, app, line.written.last);
    await app.dispose(tester);
  });

  testWidgets('refused for a place in another country, it says so, and with '
      'the pin moved the errand is posted once', (tester) async {
    final (app, line) = await openForm(
      tester,
      home: const HomePlace(
        id: 'abroad',
        label: 'Dubai Marina',
        point: GeoPoint(latitude: 25.08, longitude: 55.14),
      ),
    );
    await press(tester, _post);
    expect(find.text(l10n.errPlaceOutsideCountry), findsWidgets);
    expect(find.byType(CreateRequestPage), findsOneWidget);
    expect(line.open.single.$1, JobStatus.draft);

    await tapOn(tester, _key('map.useMyLocation'));
    await settle(tester);
    await press(tester, _post);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expect(line.written.last.pickup.point, _Phone.point);
    expectPageOf(tester, app, line.written.last);
    await app.dispose(tester);
  });

  // The old one may be live, and the server may refuse the new one. With a
  // time each of them would post itself, so there the old one goes first.
  testWidgets('without a time the new one is written before the old one is '
      'cancelled, and with one after', (tester) async {
    for (final (DateTime? scheduledAt, List<String> steps)
        in <(DateTime?, List<String>)>[
          (null, <String>['create', 'cancel', 'publish']),
          (
            DateTime.now().add(const Duration(days: 3)),
            <String>['cancel', 'create', 'publish'],
          ),
        ]) {
      final (app, line) = await openForm(tester, scheduledAt: scheduledAt);
      line.loseAnswer = 'publish';
      await press(tester, _post);
      expect(line.takeCalls(), <String>['create', 'publish']);

      await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
      await press(tester, _post);
      expect(line.takeCalls(), steps);
      expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
      expect(line.written.last.scheduledAt != null, scheduledAt != null);
      await app.dispose(tester);
    }
  });

  // With a time the old one goes first, and then the server would refuse the
  // new one. The phone's clock may say otherwise.
  testWidgets('a time that has passed by the server is not sent, and the '
      'errand that is live stays', (tester) async {
    final at = DateTime.now().add(const Duration(days: 1));
    final (app, line) = await openForm(tester, scheduledAt: at);
    line.loseAnswer = 'publish';
    await press(tester, _post);
    line.takeCalls();
    app.container
        .read(serverClockProvider)
        .sync(at.toUtc().add(const Duration(minutes: 1)));

    await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
    await press(tester, _post);
    expect(find.text(l10n.createSchedulePast), findsOneWidget);
    expect(line.takeCalls(), isEmpty);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await app.dispose(tester);
  });

  testWidgets('a time that has passed while the phone slept is not sent, and '
      'the errand that is live stays', (tester) async {
    final (app, line) = await openForm(
      tester,
      scheduledAt: clock.now().add(const Duration(hours: 1)),
    );
    line.loseAnswer = 'publish';
    await press(tester, _post);
    line.takeCalls();
    await sleep(tester, const Duration(hours: 2));

    await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
    await press(tester, _post);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expect(line.takeCalls(), isEmpty);
    expect(find.text(l10n.createSchedulePast), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('an errand a provider has answered to stays, and the corrected '
      'one stands beside it', (tester) async {
    final (app, line) = await openForm(tester);
    line.loseAnswer = 'publish';
    await press(tester, _post);
    final first = line.written.single;
    app.database.requests[first.id] = first.copyWith(
      status: JobStatus.offersReceived,
    );

    await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
    await press(tester, _post);
    expect(line.open, <Object>[
      (JobStatus.offersReceived, 'Two candles'),
      (JobStatus.published, 'Four candles'),
    ]);
    expectPageOf(tester, app, line.written.last);
    await app.dispose(tester);
  });

  testWidgets("at the day's limit the errand that is live stays live, and "
      'with its words put back its page opens', (tester) async {
    final (app, line) = await openForm(tester);
    line.loseAnswer = 'publish';
    await press(tester, _post);
    line.full = true;
    await enterInto(tester, l10n.createDescriptionLabel, 'Four candles');
    await press(tester, _post);
    expect(find.text(l10n.errOtpRateLimited), findsWidgets);
    expect(find.byType(CreateRequestPage), findsOneWidget);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);

    await enterInto(tester, l10n.createDescriptionLabel, 'Two candles');
    await press(tester, _post);
    expect(line.written, hasLength(1));
    expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('first for a business and then personal, it is posted for no '
      'business', (tester) async {
    final (app, line) = await openForm(tester);
    final db = app.database;
    final me = app.behavior.currentUserId;
    db.organizations['org-ada'] = Organization(
      id: 'org-ada',
      name: 'Ada Foods Ltd',
      ownerId: me,
      verificationStatus: VerificationStatus.verified,
      payoutAccountSet: false,
      memberCount: 1,
      activeVehicleCount: 0,
    );
    db.orgMembers['org-ada'] = <OrgMember>[
      OrgMember(
        userId: me,
        displayName: 'Ada',
        role: BusinessRole.owner,
        verificationStatus: VerificationStatus.verified,
        jobsCompleted: 0,
      ),
    ];
    app.container.invalidate(myBusinessAccountsProvider);
    await tapOn(tester, find.text(l10n.createAccountBusiness));
    line.loseAnswer = 'details';
    await press(tester, _post);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    final id = line.written.single.id;
    expect(db.requestBusinessDetails[id]?.organizationId, 'org-ada');

    await tapOn(tester, find.text(l10n.createAccountIndividual));
    await press(tester, _post);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    expect(db.requestBusinessDetails[id], isNull);
    expectPageOf(tester, app, line.written.single);
    await app.dispose(tester);
  });

  testWidgets('one button and then the other: still one errand', (
    tester,
  ) async {
    for (final (first, lost, next, status)
        in <(Finder, String, Finder, JobStatus)>[
          (_save, 'create', _post, JobStatus.published),
          (_post, 'create', _save, JobStatus.draft),
          // It was posted, so it is no draft any more and must not be called
          // one.
          (_post, 'publish', _save, JobStatus.published),
        ]) {
      final (app, line) = await openForm(tester);
      line.loseAnswer = lost;
      await press(tester, first);
      await press(tester, next);
      expect(line.written, hasLength(1));
      expect(line.open, <Object>[(status, 'Two candles')]);
      expect(
        find.text(
          status == JobStatus.draft
              ? l10n.createDraftSavedToast
              : l10n.createPublishedToast,
        ),
        findsOneWidget,
      );
      expectPageOf(tester, app, line.written.single);
      await app.dispose(tester);
    }
  });

  testWidgets('after the identity check the same errand is posted', (
    tester,
  ) async {
    final (app, line) = await openForm(tester);
    final me = app.database.users[app.behavior.currentUserId]!;
    app.behavior.customerVerificationRequired = true;
    app.database.users[me.id] = me.copyWith(
      customerVerification: VerificationStatus.unverified,
    );
    await press(tester, _post);
    expect(find.byType(CustomerVerificationPage), findsOneWidget);
    app.database.users[me.id] = me;
    app.container.read(routerProvider).pop();
    await settle(tester);

    await press(tester, _post);
    expect(line.written, hasLength(1));
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    await app.dispose(tester);
  });

  testWidgets('pressed twice in one moment it is one tap, and one page '
      'opens', (tester) async {
    for (final (first, second) in <(Finder, Finder)>[
      (_post, _post),
      (_save, _post),
    ]) {
      final (app, line) = await openForm(tester);
      final router = app.container.read(routerProvider);
      var opened = 0;
      void count() {
        if (router.state.pathParameters['id'] != null) opened++;
      }

      router.routerDelegate.addListener(count);
      // No frame in between, so the button is still on.
      await tester.tap(first);
      await tester.tap(second);
      await settle(tester);
      router.routerDelegate.removeListener(count);
      expect(opened, 1);
      expect(line.takeCalls(), <String>[
        'create',
        if (first == _post) 'publish',
      ]);
      expectPageOf(tester, app, line.written.single);
      await settle(tester);
      expect(
        app.container.read(routerProvider).state.uri.path,
        AppRoutes.customerHome,
      );
      await app.dispose(tester);
    }
  });

  // A notice that comes while the tap is on its way can open another page over
  // the form, which is then still there when the errand is posted. Another tap
  // would write another errand.
  testWidgets('once it is posted the form takes no other tap', (tester) async {
    final (app, line) = await openForm(tester);
    final answer = line.slow = Completer<void>();
    await tester.tap(_post);
    await tester.pump(const Duration(milliseconds: 100));
    unawaited(
      app.container.read(routerProvider).push(AppRoutes.customerWallet),
    );
    await settle(tester);
    answer.complete();
    line.slow = null;
    await settle(tester);
    expect(line.open, <Object>[(JobStatus.published, 'Two candles')]);
    final covered = find.byWidgetPredicate(
      (Widget w) => w is SButton && w.label == l10n.createPublish,
      skipOffstage: false,
    );
    expect(tester.widget<SButton>(covered).onPressed, isNull);
    await app.dispose(tester);
  });

  // What a tap sends is what is on the form. A pin or a word changed in that
  // moment was not what got posted.
  testWidgets('while a tap is on its way nothing on the form can be changed, '
      'and after a failure everything can', (tester) async {
    final (app, line) = await openForm(tester);
    final semantics = tester.ensureSemantics();
    Future<void> beat() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final words = find.descendant(
      of: find.widgetWithText(STextField, l10n.createDescriptionLabel),
      matching: find.byType(TextField),
    );
    final scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CreateRequestPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    String written() => tester.widget<TextField>(words).controller!.text;
    // Somebody is still typing when they press the button.
    await tester.ensureVisible(words);
    await settle(tester);
    await tester.enterText(words, 'Three candles');
    await settle(tester);
    expect(words.hitTestable(), findsOneWidget);

    final answer = line.slow = Completer<void>();
    line.loseAnswer = 'create';
    await tester.tap(_post);
    await beat();
    expect(line.takeCalls(), <String>['create']);
    expect(words.hitTestable(), findsNothing);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'Three fireworks'),
    );
    await beat();
    expect(written(), 'Three candles');
    final list = find
        .descendant(
          of: find.byType(CreateRequestPage),
          matching: find.byType(Scrollable),
        )
        .first;
    for (final (part, way) in <(Finder, double)>[
      (find.text(l10n.createAccountBusiness), -200),
      (find.byKey(const Key('service-picker-remove')), 200),
      (_key('create.photo.add'), 200),
      (_key('map.useMyLocation'), 200),
      (_key('create.when.urgent'), 200),
      (_key('create.more'), 200),
    ]) {
      await tester.scrollUntilVisible(part, way, scrollable: list);
      await beat();
      expect(part.hitTestable(), findsNothing, reason: '$part');
      await tester.tap(part, warnIfMissed: false);
      await beat();
    }
    // It can still be read from top to bottom, and a screen reader goes on to
    // what it is waiting for.
    expect(scroll.position.pixels, greaterThan(0));
    for (final label in <Pattern>[
      l10n.createWhenNow,
      l10n.urgencyUrgent,
      RegExp(RegExp.escape(l10n.createMoreDetails)),
    ]) {
      expect(find.semantics.byLabel(label), findsNothing, reason: '$label');
    }
    expect(find.semantics.byLabel(l10n.createPublish), findsOne);

    answer.complete();
    line.slow = null;
    await settle(tester);
    expect(find.text(l10n.errNetwork), findsOneWidget);
    expect(find.semantics.byLabel(l10n.urgencyUrgent), findsOne);
    await tapOn(tester, _key('create.when.urgent'));
    await tester.scrollUntilVisible(words, -200, scrollable: list);
    await tester.enterText(words, 'Four candles');
    await settle(tester);
    await press(tester, _post);
    // Neither for a business nor at the phone's position: those taps met
    // nothing.
    expect(line.open, <Object>[(JobStatus.published, 'Four candles')]);
    final posted = line.written.last;
    expect(posted.pickup.point, _home.point);
    expect(posted.urgency, Urgency.urgent);
    expect(posted.categoryId, 'errands_delivery');
    expect(app.database.requestBusinessDetails[posted.id], isNull);
    semantics.dispose();
    await app.dispose(tester);
  });
}
