import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

void main() {
  test('illustration paths parse; anything else does not', () {
    expect(
      SMeetIllustrationSpec.tryParse('illustration:5.7.1.2.0.1.2'),
      const SMeetIllustrationSpec(
        skin: 5,
        hair: 7,
        hairColour: 1,
        outfit: 2,
        scene: 0,
        pose: 1,
        accessory: 2,
      ),
    );
    expect(SMeetIllustrationSpec.tryParse('meet-p-ada/p/1.jpg'), isNull);
    expect(SMeetIllustrationSpec.tryParse('illustration:1.2.3'), isNull);
    expect(
      SMeetIllustrationSpec.tryParse('illustration:1.2.3.4.5.6.x'),
      isNull,
    );
  });

  testWidgets('SNetworkPhoto paints an illustration without a loader', (
    tester,
  ) async {
    for (var hair = 0; hair < 8; hair++) {
      await tester.pumpWidget(
        MaterialApp(
          theme: SAppTheme.dark(),
          home: SizedBox(
            width: 300,
            height: 400,
            child: SNetworkPhoto(
              path: 'illustration:$hair.$hair.$hair.$hair.$hair.$hair.$hair',
            ),
          ),
        ),
      );
      expect(find.byType(SMeetIllustration), findsOneWidget);
      expect(find.byType(SMeetPlaceholder), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });
}
