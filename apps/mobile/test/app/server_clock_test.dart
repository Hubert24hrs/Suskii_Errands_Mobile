import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/providers.dart';

import '../support/harness.dart';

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
}
