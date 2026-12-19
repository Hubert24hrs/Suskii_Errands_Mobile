import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// An icebreaker held open after you answer shows the other person's answer
/// when it arrives. Until 2026-12-19 the screen read the round once, so the
/// reveal appeared only after leaving the round and opening it again.
void main() {
  testWidgets('the reveal arrives on a round held open', (tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    app.database.meet.v5 = true;
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.meetGamePath('meet-r-1'));
    await settle(tester);

    SGameCard card() => tester.widget<SGameCard>(
      find.byKey(const ValueKey<String>('meet.round.card')),
    );
    expect(card().prompt, 'Jollof rice or fried rice?');
    expect(card().myAnswer, isNull);

    card().onChoose!(0);
    await settle(tester);
    expect(card().myAnswer, 'Jollof rice');
    expect(card().theirAnswer, isNull);
    expect(card().statusLine, 'Answered');

    // Kofi answers on his own phone: the same data, his own session.
    final kofi = MockMeetGameRepository(
      app.database,
      MockBehavior(latency: Duration.zero, currentUserId: 'user-kofi'),
    );
    final answered = kofi.answer(
      roundId: 'meet-r-1',
      answer: const GameAnswerInput.choice(0),
      idempotencyKey: 'kofi-answer',
    );
    await settle(tester);
    expect((await answered).state, GameRoundState.revealed);
    await settle(tester);

    expect(card().theirAnswer, 'Jollof rice');
    expect(card().resultLabel, 'Same pick!');
    expect(card().statusLine, isNull);
    await app.dispose(tester);
  });
}
