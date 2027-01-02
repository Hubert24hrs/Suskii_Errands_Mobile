import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/create_request_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// After this a payment is through, and its page has no countdown any more.
const Duration _paid = Duration(minutes: 10);

/// Counts how often it is asked for the start-up data, and can take its time.
class _Server extends MockBootstrapRepository {
  _Server(super.db, super.behavior);

  int asked = 0;

  /// Its next answers are written at once and come this much later.
  Duration way = Duration.zero;

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    asked++;
    final answer = await super.getBootstrap(countryCode: countryCode);
    if (way > Duration.zero) await Future<void>.delayed(way);
    return answer;
  }
}

/// Walk on a phone, 2026-12-23: the offers board was opened six minutes after
/// signing in, and an offer with nine minutes left showed fifteen. The offset
/// was measured when a page first asked for it, against the server time that
/// had come with the start of the app.
void main() {
  testWidgets('a deadline shows the time that is really left, however long the '
      'app was open before a page asked', (tester) async {
    final app = await TestApp.pump(tester);
    final boot = app.container.read(bootstrapProvider).value!;
    final serverAhead = app.behavior.serverClockSkew;

    await tester.pump(const Duration(minutes: 6));

    final offset = app.container.read(serverClockProvider).offset!;
    expect((offset - serverAhead).inSeconds.abs(), lessThan(5));
    // The countdown adds the offset to the device's clock.
    final deadline = clock.now().add(serverAhead + const Duration(minutes: 9));
    final left = deadline.difference(clock.now().add(offset));
    expect(left.inSeconds, closeTo(540, 5));
    expect(boot.serverTime.isBefore(clock.now()), isTrue);
  });

  testWidgets('a new answer of the server sets the clock again', (
    tester,
  ) async {
    final app = await TestApp.pump(tester);
    final first = app.container.read(serverClockProvider);
    await tester.pump(const Duration(minutes: 6));

    app.behavior.serverClockSkew = const Duration(minutes: 2);
    app.container.invalidate(bootstrapProvider);
    await tester.pump(const Duration(seconds: 3));

    final second = app.container.read(serverClockProvider);
    expect(second, isNot(same(first)));
    expect(second.offset!.inSeconds, closeTo(120, 5));
  });

  // What it counts with stands still while the phone sleeps, so a planned time
  // that had passed went out as one still to come (the reader's play of
  // 2027-01-02).
  group('back in the front after the phone slept', () {
    late _Server server;

    Future<TestApp> start(WidgetTester tester, {bool signedIn = false}) async {
      final app = await TestApp.pump(
        tester,
        prefs: <String, Object>{if (signedIn) 'welcome_seen': true},
        overrides: <Override>[
          bootstrapRepositoryProvider.overrideWith(
            (ref) => server = _Server(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      if (signedIn) await signInThroughUi(tester);
      return app;
    }

    /// The server's time, which the app can only learn from it.
    DateTime serverTime(TestApp app) =>
        clock.now().add(app.behavior.serverClockSkew);

    /// In seconds. The test takes some itself, which only a Stopwatch counts.
    int behind(TestApp app) =>
        serverTime(app)
            .difference(app.container.read(serverClockProvider).now())
            .inSeconds;
    final right = closeTo(0, 10);
    final twoHours = closeTo(2 * 60 * 60, 10);

    testWidgets('the clock shows the time of the server again', (tester) async {
      final app = await start(tester);
      final before = app.container.read(serverClockProvider);
      final offset = before.offset;
      await sleep(tester, const Duration(hours: 2));
      expect(app.container.read(serverClockProvider), same(before));
      expect(behind(app), right);
      expect(before.offset, offset);
      await app.dispose(tester);
    });

    testWidgets('only the clock hears of it: no page is drawn again, and what '
        'is typed stays', (tester) async {
      final app = await start(tester, signedIn: true);
      unawaited(
        app.container.read(routerProvider).push(AppRoutes.customerRequestsNew),
      );
      await settle(tester);
      await enterInto(tester, l10n.createDescriptionLabel, 'Two candles');
      final page = tester.state(find.byType(CreateRequestPage));
      final boot = app.container.read(bootstrapProvider).value;
      var heard = 0;
      app.container.listen(bootstrapProvider, (_, _) => heard++);
      app.container.listen(serverClockProvider, (_, _) => heard++);

      // It is back, and the answer is still on its way.
      server.way = const Duration(seconds: 10);
      await sleep(tester, const Duration(hours: 2));
      expect(behind(app), twoHours);
      final drawn = <Widget>[];
      debugOnRebuildDirtyWidget = (element, _) => drawn.add(element.widget);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      debugOnRebuildDirtyWidget = null;
      expect(behind(app), right);
      expect(drawn, isEmpty);
      expect(heard, 0);
      expect(app.container.read(bootstrapProvider).value, same(boot));
      expect(tester.state(find.byType(CreateRequestPage)), same(page));
      expect(find.text('Two candles'), findsOneWidget);
      await app.dispose(tester);
    });

    // The first request after a long sleep often finds no connection yet.
    testWidgets('without an answer nothing is said, and it asks once more a '
        'minute later', (tester) async {
      for (final backInTime in <bool>[true, false]) {
        final app = await start(tester);
        final before = server.asked;
        app.behavior.offline = true;
        final said = tester.widgetList<Text>(find.byType(Text)).length;
        await sleep(tester, const Duration(hours: 2));
        expect(server.asked, before + 1);
        expect(behind(app), twoHours);
        await tester.pump(const Duration(seconds: 50));
        expect(server.asked, before + 1);

        app.behavior.offline = !backInTime;
        await tester.pump(const Duration(seconds: 10));
        await settle(tester);
        expect(server.asked, before + 2);
        expect(behind(app), backInTime ? right : greaterThan(2 * 60 * 60));
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.widgetList<Text>(find.byType(Text)), hasLength(said));

        // It does not go on asking for as long as there is no connection.
        await tester.pump(const Duration(minutes: 30));
        expect(server.asked, before + 2);
        await app.dispose(tester);
      }
    });

    testWidgets('it asks once a minute at most, and never in the '
        'background', (tester) async {
      final app = await start(tester);
      final started = server.asked;
      // The start has just asked.
      await sleep(tester, const Duration(seconds: 20));
      expect(server.asked, started);
      await sleep(tester, const Duration(seconds: 20));
      expect(server.asked, started);
      await tester.pump(const Duration(seconds: 20));
      expect(server.asked, started + 1);
      // Nothing to ask while the app stays in the front.
      await tester.pump(const Duration(hours: 1));
      expect(server.asked, started + 1);

      // The phone's own clock says how long ago it was: the other one would
      // not have counted the sleep.
      app.behavior.offline = true;
      await sleep(tester, const Duration(minutes: 2));
      expect(server.asked, started + 2);
      await sleep(tester, const Duration(minutes: 2));
      expect(server.asked, started + 3);
      // What was to be asked again in a minute waits for the next return.
      const <AppLifecycleState>[
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ].forEach(tester.binding.handleAppLifecycleStateChanged);
      await tester.pump(const Duration(minutes: 30));
      expect(server.asked, started + 3);
      const <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ].forEach(tester.binding.handleAppLifecycleStateChanged);
      await app.dispose(tester);
    });

    /// What the first countdown on the page says is what is left by the
    /// server's clock.
    void expectRight(WidgetTester tester, TestApp app, {String? reason}) {
      final countdown = find.byType(SCountdownTimer).first;
      final left = tester
          .widget<SCountdownTimer>(countdown)
          .deadline
          .difference(serverTime(app));
      final text = tester
          .widget<Text>(
            find.descendant(of: countdown, matching: find.byType(Text)),
          )
          .data!;
      final [minutes, seconds] = text.split(':').map(int.parse).toList();
      expect(left, greaterThan(Duration.zero), reason: reason);
      expect(
        minutes * 60 + seconds,
        closeTo(left.inSeconds, 1),
        reason: reason,
      );
    }

    for (final (name, open)
        in <(String, Future<void> Function(WidgetTester, TestApp))>[
          (
            'an offer',
            (tester, app) async {
              await goTo(
                tester,
                app,
                AppRoutes.customerRequestDetailPath('req-1'),
              );
              await reveal(tester, find.byType(SCountdownTimer));
            },
          ),
          (
            'a payment',
            (tester, app) async {
              app.behavior.paymentConfirmDelay = _paid;
              await goTo(
                tester,
                app,
                AppRoutes.customerRequestPayPath('req-6'),
              );
              final pay = find.byWidgetPredicate(
                (Widget w) =>
                    w is SButton && w.label.startsWith(l10n.payNow('')),
              );
              if (find.byType(SCountdownTimer).evaluate().isEmpty) {
                await tapOn(tester, pay);
              }
              await reveal(tester, find.byType(SCountdownTimer));
            },
          ),
        ]) {
      testWidgets('the countdown of $name neither jumps nor begins again, '
          'however long the answer takes', (tester) async {
        for (final way in <Duration>[
          Duration.zero,
          const Duration(seconds: 15),
        ]) {
          final app = await start(tester, signedIn: true);
          await open(tester, app);
          expectRight(tester, app, reason: 'opened');
          final countdown = tester.state(find.byType(SCountdownTimer).first);

          server.way = way;
          await sleep(tester, const Duration(minutes: 2));
          expectRight(tester, app, reason: 'back, $way');
          for (var i = 0; i < 16; i++) {
            await tester.pump(const Duration(seconds: 1));
            expectRight(tester, app, reason: 'back for $i s, $way');
          }
          expect(
            tester.state(find.byType(SCountdownTimer).first),
            same(countdown),
          );
          // And the page that is opened next goes by the same clock.
          await goTo(tester, app, AppRoutes.customerHome);
          await open(tester, app);
          expectRight(tester, app, reason: 'opened again, $way');
          await app.dispose(tester);
          await tester.pump(_paid);
        }
      });

      testWidgets("the countdown of $name is right when the phone's clock was "
          'set meanwhile', (tester) async {
        for (final moved in const <Duration>[
          Duration(hours: 1),
          Duration(minutes: 3),
        ]) {
          final app = await start(tester, signedIn: true);
          app.behavior.serverClockSkew -= moved;
          await sleep(tester, moved + const Duration(minutes: 1));
          await open(tester, app);
          expectRight(tester, app, reason: '$moved');
          await app.dispose(tester);
          await tester.pump(_paid);
        }
      });
    }
  });
}
