import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

Widget _app(Widget child, {bool hat = true, bool still = false}) => MaterialApp(
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: SHolidayScope(
        hat: hat,
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  ),
);

/// The hat's motion moves at most 50 ms a frame, so time is pumped in
/// frames, as a device would draw them.
Future<void> _frames(WidgetTester tester, Duration total) async {
  const frame = Duration(milliseconds: 16);
  for (var t = Duration.zero; t < total; t += frame) {
    await tester.pump(frame);
  }
}

void main() {
  setUp(SSantaHatLogo.resetLanded);

  test('the season runs from 1 December to 6 January', () {
    expect(SHolidaySeason.contains(DateTime(2026, 11, 30, 23, 59)), isFalse);
    expect(SHolidaySeason.contains(DateTime(2026, 12)), isTrue);
    expect(SHolidaySeason.contains(DateTime(2026, 12, 25, 12)), isTrue);
    expect(SHolidaySeason.contains(DateTime(2026, 12, 31, 23, 59)), isTrue);
    expect(SHolidaySeason.contains(DateTime(2027)), isTrue);
    expect(SHolidaySeason.contains(DateTime(2027, 1, 6, 23, 59)), isTrue);
    expect(SHolidaySeason.contains(DateTime(2027, 1, 7)), isFalse);
    expect(SHolidaySeason.contains(DateTime(2027, 6, 15)), isFalse);
  });

  testWidgets('no hat outside a scope or out of season', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SBrandMark(heroTag: null)));
    expect(find.byType(SSantaHatLogo), findsNothing);

    await tester.pumpWidget(_app(const SBrandMark(heroTag: null), hat: false));
    expect(find.byType(SSantaHatLogo), findsNothing);
  });

  testWidgets('in season the logo drops its hat once, and a logo shown later '
      'already wears it', (tester) async {
    await tester.pumpWidget(_app(const SBrandMark(heroTag: null)));
    expect(find.byType(SSantaHatLogo), findsOneWidget);
    expect(
      tester.widget<SSantaHatLogo>(find.byType(SSantaHatLogo)).drop,
      isTrue,
    );
    expect(SSantaHatLogo.hasLanded, isFalse);

    // 0.2 s delay, 0.7 s before the drop, 0.62 s falling.
    await _frames(tester, const Duration(seconds: 2));
    expect(SSantaHatLogo.hasLanded, isTrue);
    // The glint and the settle end, and the logo stops asking for frames.
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _app(const SBrandMark(key: ValueKey<int>(2), heroTag: null)),
    );
    expect(
      tester.widget<SSantaHatLogo>(find.byType(SSantaHatLogo)).drop,
      isFalse,
    );
  });

  testWidgets('onLand fires once, and a tap tosses the hat and it settles', (
    tester,
  ) async {
    var lands = 0;
    await tester.pumpWidget(
      _app(
        SSantaHatLogo(
          onLand: () => lands++,
          child: const SizedBox(width: 120, height: 136),
        ),
      ),
    );
    await _frames(tester, const Duration(seconds: 2));
    expect(lands, 1);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(SSantaHatLogo));
    await _frames(tester, const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(lands, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with reduced motion the hat is simply on', (tester) async {
    await tester.pumpWidget(
      _app(
        const SSantaHatLogo(child: SizedBox(width: 120, height: 136)),
        still: true,
      ),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  test('the hat paints into a picture', () {
    final recorder = ui.PictureRecorder();
    paintSantaHat(Canvas(recorder), swing: -0.3, shadow: true);
    final image = recorder.endRecording().toImageSync(100, 100);
    expect(image.width, 100);
    image.dispose();
  });
}
