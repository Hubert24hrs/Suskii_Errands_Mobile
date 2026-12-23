import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_mobile/app/router.dart';

import 'harness.dart';

/// Opens [route] the way a tap inside the app does.
Future<void> goTo(WidgetTester tester, TestApp app, String route) async {
  app.container.read(routerProvider).go(route);
  await settle(tester);
}

/// The topmost route's vertical list (a sheet's when one is open).
Finder get _mainList => find
    .byWidgetPredicate(
      (Widget w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .last;

/// Scrolls the page's main list until [finder] is built and on screen.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200, scrollable: _mainList);
  }
  await tester.ensureVisible(finder.first);
  await settle(tester);
}

Future<void> tapOn(WidgetTester tester, Finder finder) async {
  await reveal(tester, finder);
  await tester.tap(finder.first);
  await settle(tester);
}

/// Types into the field labelled [label]: the design system's fields carry
/// their label as a Text above the input.
Future<void> enterInto(WidgetTester tester, String label, String value) async {
  await reveal(tester, find.text(label));
  final field = find.descendant(
    of: find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (Widget w) => w is STextField || w is SMoneyField || w is SPhoneField,
      ),
    ),
    matching: find.byType(TextField),
  );
  // The first input of a phone field is its country code; the other two have only one.
  await tester.enterText(field.last, value);
  await settle(tester);
}
