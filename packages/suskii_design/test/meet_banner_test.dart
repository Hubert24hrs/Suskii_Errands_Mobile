import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

const String _title = 'Suskii Meet';
const String _tagline = 'Everything new & naughty';

Widget _banner({
  required VoidCallback onTap,
  bool animate = false,
  double width = 360,
  double textScale = 1,
}) => MaterialApp(
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: SMeetBanner(
              title: _title,
              tagline: _tagline,
              hint: 'Opens Suskii Meet',
              onTap: onTap,
              animate: animate,
            ),
          ),
        ),
      ),
    ),
  ),
);

/// Pumps frames until nothing asks for another, or [limit] passes.
Future<bool> _settles(WidgetTester tester, Duration limit) async {
  const frame = Duration(milliseconds: 16);
  for (var t = Duration.zero; t < limit; t += frame) {
    await tester.pump(frame);
    if (!tester.binding.hasScheduledFrame) return true;
  }
  return false;
}

void main() {
  testWidgets('a 16:9 card with the name and tagline, read as one button', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_banner(onTap: () {}));
    final size = tester.getSize(find.byType(SMeetBanner));
    expect(size.width / size.height, moreOrLessEquals(16 / 9, epsilon: 0.01));
    expect(find.text(_title), findsOneWidget);
    expect(find.text(_tagline), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('$_title. $_tagline')),
      isSemantics(
        isButton: true,
        hasTapAction: true,
        hint: 'Opens Suskii Meet',
      ),
    );
    semantics.dispose();
  });

  testWidgets('a tap opens it; a long press pours instead', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_banner(onTap: () => taps++, animate: true));
    expect(await _settles(tester, const Duration(seconds: 20)), isTrue);

    await tester.tap(find.byType(SMeetBanner));
    await tester.pump();
    expect(taps, 1);

    await tester.longPress(find.byType(SMeetBanner));
    await tester.pump();
    expect(taps, 1);
    expect(await _settles(tester, const Duration(seconds: 20)), isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final (double width, double scale) in <(double, double)>[
    (320, 1),
    (360, 1),
    (411, 1),
    (360, 1.3),
  ]) {
    testWidgets('no sticker rests on the words at ${width}dp, text x$scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        _banner(onTap: () {}, width: width, textScale: scale),
      );
      final floodFinder = find.byType(SStickerFlood);
      final box = tester.getRect(floodFinder);
      final obstacle = tester.widget<SStickerFlood>(floodFinder).obstacle!;

      // The words sit inside the shape the stickers flow round.
      for (final words in <String>[_title, _tagline]) {
        final rect = tester.getRect(find.text(words)).shift(-box.topLeft);
        expect(
          obstacle.outerRect.contains(rect.topLeft) &&
              obstacle.outerRect.contains(rect.bottomRight),
          isTrue,
          reason: '"$words" at $rect is outside ${obstacle.outerRect}',
        );
      }

      final still = SStickerFlood.debugStillLayout(
        box.size,
        obstacle: obstacle,
      );
      expect(still.centres.length, greaterThan(30));
      for (final c in still.centres) {
        // Clear of the words, with no more than the resting jitter eaten
        // out of the margin.
        final inside = obstacle.inflate(still.margin * 0.7);
        expect(inside.contains(c), isFalse, reason: 'sticker at $c');
        expect(
          (Offset.zero & box.size).deflate(still.margin * 0.8).contains(c),
          isTrue,
          reason: 'sticker at $c leaves the card',
        );
      }
      // The same on every device.
      final again = SStickerFlood.debugStillLayout(
        box.size,
        obstacle: obstacle,
      );
      expect(again.centres, still.centres);
    });
  }

  testWidgets('the pour comes to rest and stops asking for frames', (
    tester,
  ) async {
    await tester.pumpWidget(_banner(onTap: () {}, animate: true));
    expect(tester.binding.hasScheduledFrame, isTrue);
    expect(await _settles(tester, const Duration(seconds: 20)), isTrue);
  });

  testWidgets('every sticker on the sheet draws', (tester) async {
    expect(SStickerFlood.sheet, containsAll(SStickerFlood.meetStickers));
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 300,
          child: SStickerFlood(
            stickers: SStickerFlood.sheet.toList(),
            animate: false,
            child: const ColoredBox(color: Colors.white),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
