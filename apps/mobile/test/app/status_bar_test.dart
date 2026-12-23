import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/in_app_launch.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/call_page.dart';
import 'package:suskii_mobile/features/shared/photo_viewer.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// 2026-12-23, on a phone: the clock and the battery stood white on the cream
/// pages, because a see-through top bar counts as black.
void main() {
  final onePixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;

  for (final (mode, readable) in <(ThemeMode, Brightness)>[
    (ThemeMode.light, Brightness.dark),
    (ThemeMode.dark, Brightness.light),
  ]) {
    testWidgets("the phone's clock can be read (${mode.name})", (tester) async {
      _strip(tester);
      final app = await TestApp.pump(tester, themeMode: mode);
      expect(find.byType(AppBar), findsNothing);
      expect(icons(), readable, reason: 'a page without a top bar');

      await signInThroughUi(tester);
      await goTo(tester, app, AppRoutes.customerSettings);
      expect(find.byType(AppBar), findsOneWidget);
      expect(icons(), readable, reason: 'a page with a top bar');

      // A photo fills the screen on black, whatever the theme.
      unawaited(showPhotoViewer(tester.element(find.byType(AppBar)), onePixel));
      await settle(tester);
      expect(icons(), Brightness.light);
      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);
      expect(icons(), readable);
      await app.dispose(tester);
    });

    testWidgets('and on a page with a ground of its own (${mode.name})', (
      tester,
    ) async {
      _strip(tester);
      final app = await TestApp.pump(tester, themeMode: mode);
      await signInThroughUi(tester);
      app.database.meet.v5 = true;
      Future<void> open(String route) async {
        app.container
            .read(routerProvider)
            .go(route, extra: const InAppLaunch());
        await settle(tester);
      }

      await open(AppRoutes.meetDiscover);
      expect(icons(), readable, reason: 'a page of Meet like any other');
      await open(AppRoutes.meetProfilePath('meet-p-tobi'));
      expect(find.byType(AppBar), findsOneWidget);
      expect(icons(), Brightness.light, reason: 'over their photo');
      await open(AppRoutes.meetStatusPath('nobody'));
      expect(icons(), Brightness.light, reason: 'a status that is gone');

      await goTo(tester, app, AppRoutes.customerRequestCallPath('req-3'));
      expect(find.byType(CallPage), findsOneWidget);
      expect(
        icons(),
        mode == ThemeMode.light ? Brightness.light : Brightness.dark,
        reason: 'a call stands on the opposite of the theme',
      );
      await app.dispose(tester);
    });
  }
}

/// The strip the clock stands on. A page that begins below it has no say.
void _strip(WidgetTester tester) {
  tester.view.padding = FakeViewPadding(
    top: 24 * tester.view.devicePixelRatio,
  );
  addTearDown(tester.view.resetPadding);
}
