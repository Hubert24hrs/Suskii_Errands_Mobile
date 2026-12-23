@Tags(<String>['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/app.dart';
import 'package:suskii_mobile/app/preferences.dart';

import '../support/harness.dart';

/// The first-run journey, screen by screen, in both themes: sign-in → home.
/// These are the goldens the redesign is reviewed against;
/// `flutter test --update-goldens` re-records them.
void main() {
  for (final ThemeMode mode in <ThemeMode>[ThemeMode.dark, ThemeMode.light]) {
    final theme = mode.name;
    testWidgets('first run ($theme)', (tester) async {
      final app = await TestApp.pump(tester, themeMode: mode);
      await expectLater(
        find.byType(SuskiiApp),
        matchesGoldenFile('../goldens/auth_$theme.png'),
      );

      await signInThroughUi(tester);
      await expectLater(
        find.byType(SuskiiApp),
        matchesGoldenFile('../goldens/home_$theme.png'),
      );
      await app.dispose(tester);
    });

    testWidgets('first run where Suskii is not open ($theme)', (tester) async {
      final app = await TestApp.pump(
        tester,
        themeMode: mode,
        overrides: [deviceCountryProvider.overrideWithValue('GH')],
      );
      await expectLater(
        find.byType(SuskiiApp),
        matchesGoldenFile('../goldens/closed_country_$theme.png'),
      );
      await app.dispose(tester);
    });
  }
}
