import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/call_page.dart';

/// A call that connects when the test says so.
class _Calls implements CallAdapter {
  final Completer<CallSession> connected = Completer<CallSession>();
  final StreamController<CallEvent> states = StreamController<CallEvent>();
  final List<String> ended = <String>[];

  void connect() => connected.complete(
    CallSession(
      sessionId: 'call-1',
      jobId: 'job-1',
      expiresAt: DateTime.utc(2026, 12, 24, 12),
    ),
  );

  @override
  Future<CallSession> startCall(
    String jobId, {
    required String idempotencyKey,
  }) => connected.future;

  @override
  Stream<CallEvent> events(String sessionId) => states.stream;

  @override
  Future<void> setMuted(String sessionId, {required bool muted}) async {}

  @override
  Future<void> endCall(String sessionId) async => ended.add(sessionId);
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05;
  final y = b.computeLuminance() + 0.05;
  return x > y ? x / y : y / x;
}

void main() {
  late _Calls calls;

  /// The errand's page with the call page on top of it, still connecting.
  Future<AppLocalizations> open(
    WidgetTester tester, {
    ThemeData? theme,
    bool autoStart = true,
  }) async {
    // Made here, not in setUp: its answers come on the test's own clock.
    calls = _Calls();
    final router = GoRouter(
      routes: <RouteBase>[
        GoRoute(path: '/', builder: (_, _) => const Text('the errand')),
        GoRoute(
          path: '/call',
          builder: (_, _) =>
              CallPage(jobId: 'job-1', returnPath: '/', autoStart: autoStart),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [callAdapterProvider.overrideWithValue(calls)],
        child: MaterialApp.router(
          routerConfig: router,
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    unawaited(router.push('/call'));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byType(CallPage)));
    expect(
      find.text(l10n.callConnecting),
      autoStart ? findsOneWidget : findsNothing,
    );
    return l10n;
  }

  // A tap on Call by mistake, taken back at once: the page had no call to hang
  // up yet, so the other phone went on ringing, and whoever answered it heard
  // a microphone that nobody had a page for.
  for (final (how, leave) in <(String, Future<void> Function(WidgetTester))>[
    ('the red button', (tester) => tester.tap(find.byIcon(Icons.call_end))),
    ("the phone's Back", (tester) => tester.binding.handlePopRoute()),
  ]) {
    testWidgets('left by $how while connecting, the call is ended', (
      tester,
    ) async {
      await open(tester);
      await leave(tester);
      await tester.pumpAndSettle();
      expect(find.byType(CallPage), findsNothing);
      expect(calls.ended, isEmpty, reason: 'there is no call to end yet');

      calls.connect();
      await tester.pumpAndSettle();
      expect(calls.ended, <String>['call-1']);
    });
  }

  // 2026-12-31, on a phone: the page stands on the opposite of the theme, and
  // Cancel was the theme's own dark blue on near-black.
  for (final (name, theme) in <(String, ThemeData)>[
    ('light', SAppTheme.light()),
    ('dark', SAppTheme.dark()),
  ]) {
    for (final failed in <bool>[true, false]) {
      final page = failed ? 'failed call' : 'call not started yet';
      testWidgets('Cancel can be read on a $page ($name)', (tester) async {
        final l10n = await open(tester, theme: theme, autoStart: failed);
        if (failed) {
          calls.connected.completeError(Exception('no line'));
          await tester.pumpAndSettle();
        }
        final words = tester.widget<RichText>(
          find.descendant(
            of: find.text(l10n.actionCancel),
            matching: find.byType(RichText),
          ),
        );
        final ground = tester
            .widget<Scaffold>(
              find.descendant(
                of: find.byType(CallPage),
                matching: find.byType(Scaffold),
              ),
            )
            .backgroundColor!;
        expect(
          _contrast(words.text.style!.color!, ground),
          greaterThanOrEqualTo(4.5),
        );
      });
    }
  }

  testWidgets('a call that connects with its page open goes on', (
    tester,
  ) async {
    final l10n = await open(tester);
    calls.connect();
    await tester.pumpAndSettle();
    calls.states.add(const CallEvent(state: CallState.active));
    await tester.pumpAndSettle();
    expect(find.text(l10n.callActive), findsOneWidget);
    expect(calls.ended, isEmpty);

    await tester.tap(find.byIcon(Icons.call_end));
    await tester.pumpAndSettle();
    expect(find.byType(CallPage), findsNothing);
    expect(calls.ended, contains('call-1'));
  });
}
