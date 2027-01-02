import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_mobile/features/provider/provider_tools_page.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05;
  final y = b.computeLuminance() + 0.05;
  return math.max(x, y) / math.min(x, y);
}

/// The bars were 90 % of the brand's colour at their strongest. On the blue of
/// the new logo neither the place nor the number could be read there.
void main() {
  for (final (name, theme) in <(String, ThemeData)>[
    ('light', SAppTheme.light()),
    ('light with the drawings', SAppTheme.light(doodle: true)),
    ('dark', SAppTheme.dark()),
    ('dark with the drawings', SAppTheme.dark(doodle: true)),
  ]) {
    test('the words on every demand bar can be read: $name', () {
      for (var step = 0; step <= 10; step++) {
        final bar = demandBarColor(theme, step / 10);
        expect(
          _contrast(theme.colorScheme.onSurface, bar),
          greaterThanOrEqualTo(4.5),
          reason: 'intensity ${step / 10}',
        );
      }
    });

    test('more demand is a stronger bar: $name', () {
      final card = theme.cardTheme.color!;
      final steps = <double>[
        for (var i = 0; i <= 4; i++)
          _contrast(demandBarColor(theme, i / 4), card),
      ];
      for (var i = 1; i < steps.length; i++) {
        expect(steps[i], greaterThan(steps[i - 1]));
      }
    });
  }
}
