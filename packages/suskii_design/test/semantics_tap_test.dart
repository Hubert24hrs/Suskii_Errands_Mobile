import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

// A component that merges its children into one node with excludeSemantics
// also drops the tap of the InkWell or GestureDetector inside it, so the node
// must carry the tap itself. Without it TalkBack reads the label and finds
// nothing to press: the 2026-12-19 device run found "Get Gold" that way, and
// every SButton was the same (audit 2026-12-19).

Widget _host(Widget child) => MaterialApp(
  theme: SAppTheme.dark(),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('a screen reader can press an SButton', (tester) async {
    final semantics = tester.ensureSemantics();
    var presses = 0;
    await tester.pumpWidget(
      _host(SButton(label: 'Get Gold', onPressed: () => presses++)),
    );
    final node = tester.getSemantics(find.bySemanticsLabel('Get Gold'));
    expect(node, isSemantics(isButton: true, hasTapAction: true));
    tester.semantics.tap(find.semantics.byLabel('Get Gold'));
    expect(presses, 1);
    semantics.dispose();
  });

  testWidgets('a disabled or loading SButton offers nothing to press', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_host(const SButton(label: 'Pay')));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Pay')),
      isSemantics(isButton: true, hasTapAction: false),
    );
    await tester.pumpWidget(
      _host(SButton(label: 'Pay', loading: true, onPressed: () {})),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Pay')),
      isSemantics(isButton: true, hasTapAction: false),
    );
    semantics.dispose();
  });

  testWidgets('a screen reader can like and pass from the action rail', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var liked = 0;
    var passed = 0;
    await tester.pumpWidget(
      _host(
        SActionRail(
          onLike: () => liked++,
          onPass: () => passed++,
          likeLabel: 'Like',
          passLabel: 'Pass',
        ),
      ),
    );
    for (final label in <String>['Like', 'Pass']) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node, isSemantics(isButton: true, hasTapAction: true));
      tester.semantics.tap(find.semantics.byLabel(label));
    }
    expect((liked, passed), (1, 1));
    semantics.dispose();
  });

  // The rule above, for every component: a Semantics with excludeSemantics
  // whose child taps must have an onTap of its own. A plain scan, so a new
  // component cannot reintroduce the gap without failing here.
  test('no component hides a tap behind excludeSemantics', () {
    final offenders = <String>[];
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    for (final file in files) {
      final source = file.readAsStringSync();
      for (final match in RegExp(r'Semantics\(').allMatches(source)) {
        var depth = 1;
        var end = match.end;
        while (depth > 0 && end < source.length) {
          final c = source[end];
          if (c == '(') depth++;
          if (c == ')') depth--;
          end++;
        }
        final args = source.substring(match.end, end);
        final split = args.indexOf('child:');
        if (split < 0) continue;
        final head = args.substring(0, split);
        final child = args.substring(split);
        if (!head.contains('excludeSemantics: true')) continue;
        final childTaps = RegExp(r'\b(onTap|onPressed|onLongPress)\s*:')
            .hasMatch(child);
        if (childTaps && !head.contains('onTap:')) {
          final line = '\n'.allMatches(source.substring(0, match.start)).length;
          offenders.add('${file.path}:${line + 1}');
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
