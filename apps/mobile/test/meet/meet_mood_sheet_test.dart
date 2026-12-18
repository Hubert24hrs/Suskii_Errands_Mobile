import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// The mood sheet holds every mood in `kMeetMoods` plus "No mood". With
/// thirteen moods it outgrew the default half-height sheet and overflowed
/// under the Meet tab bar (2026-12-18), so "Flirty" and "No mood" could not be
/// reached. A layout overflow fails a widget test, so this runs on a small
/// phone at a large text size, where the overflow is worst.
void main() {
  for (final textScale in <double>[1, 1.3]) {
    testWidgets('every mood and "No mood" can be reached (text x$textScale)', (
      tester,
    ) async {
      final app = await TestApp.pump(
        tester,
        prefs: const <String, Object>{'welcome_seen': true},
        size: const Size(360, 640),
        textScale: textScale,
      );
      app.database.meet.v5 = true;
      await signInThroughUi(tester);
      app.container.read(routerProvider).go(AppRoutes.meetExplore);
      await settle(tester);

      await tester.tap(
        find.byKey(const ValueKey<String>('meet.explore.moods')),
      );
      await settle(tester);

      for (final mood in <String>[...kMeetMoods, 'clear']) {
        final chip = find.byKey(ValueKey<String>('meet.mood.$mood'));
        expect(chip, findsOneWidget, reason: mood);
        await tester.ensureVisible(chip);
        await tester.pump();
        expect(
          tester.getRect(chip).bottom,
          lessThanOrEqualTo(640),
          reason: mood,
        );
      }

      await tester.tap(find.byKey(const ValueKey<String>('meet.mood.clear')));
      await settle(tester);
      expect(
        find.byKey(const ValueKey<String>('meet.mood.clear')),
        findsNothing,
      );
      await app.dispose(tester);
    });
  }
}
