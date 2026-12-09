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
  group('SHeroButton', () {
    testWidgets('a rounded rectangle; a tap acts; it reads as one button '
        'with a hint', (tester) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      await tester.pumpWidget(
        _app(
          SHeroButton(
            label: 'Suskii AI',
            semanticsHint: 'Ask Suskii for anything',
            icon: Icons.auto_awesome_rounded,
            onPressed: () => taps++,
          ),
        ),
      );
      expect(tester.getSize(find.byType(SHeroButton)).height, 64);
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(SHeroButton),
          matching: find.byType(DecoratedBox),
        ),
      );
      final shape = (box.decoration as ShapeDecoration).shape;
      expect(shape, isA<RoundedRectangleBorder>());
      expect((shape as RoundedRectangleBorder).borderRadius, SRadius.borderMd);
      // Near a corner is still the button: no point cut off.
      final rect = tester.getRect(find.byType(SHeroButton));
      await tester.tapAt(rect.topLeft + const Offset(6, 6));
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

    testWidgets('a fill of its own: white words over black and the art '
        'faint behind them', (tester) async {
      const art = AssetImage('missing.png');
      await tester.pumpWidget(
        _app(
          SHeroButton(
            label: 'New request',
            icon: Icons.add_rounded,
            height: 72,
            color: SColors.brandNavy,
            foreground: Colors.white,
            image: art,
            imageOpacity: 0.18,
            onPressed: () {},
          ),
        ),
      );
      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: find.byType(SHeroButton),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as ShapeDecoration;
      expect(decoration.color, SColors.brandNavy);
      expect(decoration.gradient, isNull);
      expect(decoration.image?.image, art);
      expect(decoration.image?.opacity, 0.18);
      final label = tester.widget<RichText>(
        find.descendant(
          of: find.text('New request'),
          matching: find.byType(RichText),
        ),
      );
      expect(label.text.style?.color, Colors.white);
      expect(
        tester
            .widget<IconTheme>(
              find
                  .ancestor(
                    of: find.byIcon(Icons.add_rounded),
                    matching: find.byType(IconTheme),
                  )
                  .first,
            )
            .data
            .color,
        Colors.white,
      );
      // The missing test asset fails to load quietly; nothing else throws.
      tester.takeException();
    });

    testWidgets('labelWeight makes the label heavier, axis and all', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          SHeroButton(
            label: 'New request',
            labelWeight: FontWeight.w800,
            onPressed: () {},
          ),
        ),
      );
      final style = tester
          .widget<RichText>(
            find.descendant(
              of: find.byType(SHeroButton),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style!;
      expect(style.fontWeight, FontWeight.w800);
      // Manrope is variable: without the axis the glyphs stay at 700.
      expect(style.fontVariations, <FontVariation>[
        const FontVariation.weight(800),
      ]);
    });

    testWidgets('without onPressed it is disabled', (tester) async {
      await tester.pumpWidget(
        _app(
          const SHeroButton(
            label: 'New request',
            onPressed: null,
            variant: SButtonVariant.secondary,
          ),
        ),
      );
      await tester.tap(find.byType(SHeroButton), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('New request'), findsOneWidget);
    });
  });

  test('the tools art ships with the package', () {
    expect(SArt.serviceTools.assetName, 'assets/art/service_tools.jpg');
    expect(SArt.serviceTools.package, 'suskii_design');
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
          SHeroButton(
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
