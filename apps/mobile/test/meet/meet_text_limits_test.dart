import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// The boxes of Meet take what the server takes and no more (finding M14).
/// A longer answer was refused without a word about its length, and that of
/// a prompt was lost with its dialog.
void main() {
  Finder byKey(String key) => find.byKey(ValueKey<String>(key));

  Future<TestApp> open(
    WidgetTester tester,
    String route, {
    void Function(MockMeetDatabase meet)? prepare,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    app.database.meet.v5 = true;
    prepare?.call(app.database.meet);
    app.container.read(routerProvider).go(AppRoutes.meet);
    await settle(tester);
    app.container.read(routerProvider).go(route);
    await settle(tester);
    return app;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = byKey(key);
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  /// Types [most] letters and ten more, and expects the count to say so.
  Future<void> overfill(WidgetTester tester, String key, int most) async {
    await tester.enterText(byKey(key), 'a' * (most + 10));
    await settle(tester);
    expect(find.text('$most/$most'), findsOneWidget);
  }

  testWidgets('a status: 200, with the count in sight', (tester) async {
    final app = await open(tester, AppRoutes.meetStatusNew);
    await overfill(tester, 'meet.status.text', 200);
    await tap(tester, 'meet.status.post');
    final mine = app.database.meet.statuses.singleWhere(
      (s) => s.profileId == 'meet-p-ada',
    );
    expect(mine.body, hasLength(200));
    await app.dispose(tester);
  });

  testWidgets('a game answer in words: 150', (tester) async {
    final app = await open(
      tester,
      AppRoutes.meetGamePath('meet-r-free'),
      prepare: (meet) => meet.rounds['meet-r-free'] = MockMeetRound(
        id: 'meet-r-free',
        conversationId: 'meet-c-2',
        gameKey: 'light_truth_or_dare',
        prompt: 'What song do you know every word of?',
        options: null,
        startedBy: 'meet-p-kofi',
        createdAt: DateTime.now().toUtc(),
      ),
    );
    await overfill(tester, 'meet.round.text', 150);
    await tap(tester, 'meet.round.send');
    final answer =
        app.database.meet.rounds['meet-r-free']!.answers['meet-p-ada'];
    expect(answer?.text, hasLength(150));
    await app.dispose(tester);
  });

  testWidgets('the answer to a prompt: 150', (tester) async {
    final app = await open(tester, AppRoutes.meetMeEdit);
    await tester.scrollUntilVisible(
      byKey('meet.edit.addPrompt'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tap(tester, 'meet.edit.addPrompt');
    await tester.tap(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(ListTile),
          )
          .first,
    );
    await settle(tester);
    await overfill(tester, 'meet.prompt.answer', 150);
    await tap(tester, 'meet.prompt.save');
    final prompts = app.database.meet.people['meet-p-ada']!.prompts;
    expect(prompts, hasLength(2));
    expect(prompts.last.answer, hasLength(150));
    await app.dispose(tester);
  });
}
