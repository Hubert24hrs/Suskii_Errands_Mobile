import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

const List<String> _lines = <String>[
  'Suskii AI',
  'Ask Suskii for errands & other services',
  'Ask Suskii for Suskii Meet related questions',
  'What can Suskii help you with today?',
];

Widget _app(Widget child, {bool still = false}) => MaterialApp(
  theme: SAppTheme.light(),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: Scaffold(
        body: Center(child: SizedBox(width: 320, child: child)),
      ),
    ),
  ),
);

Future<void> _frames(WidgetTester tester, Duration total) async {
  const frame = Duration(milliseconds: 16);
  for (var t = Duration.zero; t < total; t += frame) {
    await tester.pump(frame);
  }
}

void main() {
  group('SLensBorder', () {
    const rect = Rect.fromLTWH(0, 0, 300, 72);
    final path = SLensBorder.lensPath(rect);

    test('is a lens: full height in the middle, points at the ends', () {
      expect(path.contains(rect.center), isTrue);
      expect(path.contains(const Offset(150, 2)), isTrue);
      expect(path.contains(const Offset(150, 70)), isTrue);
      for (final corner in <Offset>[
        rect.topLeft + const Offset(4, 4),
        rect.topRight + const Offset(-4, 4),
        rect.bottomLeft + const Offset(4, -4),
        rect.bottomRight + const Offset(-4, -4),
      ]) {
        expect(path.contains(corner), isFalse, reason: '$corner');
      }
      // Touches the box at the middle of each side, and goes no further.
      expect(path.contains(const Offset(150, 0.5)), isTrue);
      expect(path.contains(const Offset(150, -0.5)), isFalse);
      expect(path.contains(const Offset(150, 71.5)), isTrue);
      expect(path.contains(const Offset(150, 72.5)), isFalse);
      expect(path.contains(const Offset(1, 36)), isTrue);
      expect(path.contains(const Offset(-0.5, 36)), isFalse);
      expect(path.contains(const Offset(299, 36)), isTrue);
      expect(path.contains(const Offset(300.5, 36)), isFalse);
    });

    test('halfHeightAt follows the outline, the same at both ends', () {
      const size = Size(300, 72);
      expect(SLensBorder.halfHeightAt(size, 150), moreOrLessEquals(36));
      expect(
        SLensBorder.halfHeightAt(size, 0),
        moreOrLessEquals(0, epsilon: 1e-6),
      );
      expect(
        SLensBorder.halfHeightAt(size, 40),
        moreOrLessEquals(SLensBorder.halfHeightAt(size, 260)),
      );
      for (final x in <double>[20, 40, 80, 120]) {
        final h = SLensBorder.halfHeightAt(size, x);
        expect(path.contains(Offset(x, 36 - h + 1)), isTrue, reason: 'x $x');
        expect(path.contains(Offset(x, 36 - h - 1)), isFalse, reason: 'x $x');
      }
    });

    test('a right-angled tip is an ellipse-like round end', () {
      const size = Size(300, 72);
      expect(
        SLensBorder.halfHeightAt(size, 10, tipAngle: 90),
        greaterThan(SLensBorder.halfHeightAt(size, 10)),
      );
    });
  });

  group('SLensButton', () {
    testWidgets('a tap acts; it reads as one button with a hint', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(
        _app(
          SLensButton(
            label: 'Suskii AI',
            semanticsHint: 'Ask Suskii for anything',
            icon: Icons.auto_awesome_rounded,
            onPressed: () => taps++,
          ),
        ),
      );
      expect(tester.getSize(find.byType(SLensButton)).height, 72);
      await tester.tap(find.byType(SLensButton));
      await tester.pumpAndSettle();
      expect(taps, 1);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Suskii AI')),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          hint: 'Ask Suskii for anything',
        ),
      );
      semantics.dispose();
    });

    testWidgets('without onPressed it is disabled', (tester) async {
      await tester.pumpWidget(
        _app(
          const SLensButton(
            label: 'New request',
            onPressed: null,
            variant: SButtonVariant.secondary,
          ),
        ),
      );
      await tester.tap(find.byType(SLensButton), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('New request'), findsOneWidget);
    });
  });

  group('SParticleText', () {
    testWidgets('still: the chosen line as plain text', (tester) async {
      await tester.pumpWidget(
        _app(
          const SizedBox(
            height: 72,
            child: SParticleText(
              texts: _lines,
              stillText: 'Ask Suskii for errands & other services',
              animate: false,
            ),
          ),
        ),
      );
      expect(
        find.text('Ask Suskii for errands & other services'),
        findsOneWidget,
      );
      // Nothing keeps asking for frames.
      await tester.pumpAndSettle();
    });

    testWidgets('reduce motion keeps it still too', (tester) async {
      await tester.pumpWidget(
        _app(
          const SizedBox(height: 72, child: SParticleText(texts: _lines)),
          still: true,
        ),
      );
      expect(find.text('Suskii AI'), findsOneWidget);
    });

    testWidgets('animated: each line dissolves and the next gathers, and it '
        'sleeps while a line is whole', (tester) async {
      await tester.pumpWidget(
        _app(
          SLensButton(
            label: 'Suskii AI',
            onPressed: () {},
            child: const SParticleText(texts: _lines),
          ),
        ),
      );
      // The lines are painted, not laid out as text a finder can see.
      expect(find.text('Suskii AI'), findsNothing);
      // Reading the words' pixels back is real asynchronous work.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      // Whole, holding: no frames asked for.
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isFalse);
      // Hold, dissolve, pause, gather: frames while the dust moves.
      await tester.pump(const Duration(milliseconds: 3600));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await _frames(tester, const Duration(milliseconds: 2400));
      await tester.pump(const Duration(milliseconds: 500));
      await _frames(tester, const Duration(milliseconds: 2400));
      // The second line is whole and it sleeps again.
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
