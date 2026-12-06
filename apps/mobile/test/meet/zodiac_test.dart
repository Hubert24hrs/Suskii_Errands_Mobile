import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/features/meet/profile/zodiac.dart';

void main() {
  test('unknown signs give nothing', () {
    expect(zodiacCompatibility(null, 'leo'), isNull);
    expect(zodiacCompatibility('leo', 'ophiuchus'), isNull);
  });

  test('every pair is symmetric, deterministic and within 30 to 99', () {
    for (final a in MeetBasics.zodiacValues) {
      for (final b in MeetBasics.zodiacValues) {
        final ab = zodiacCompatibility(a, b)!;
        expect(zodiacCompatibility(b, a), ab, reason: '$a/$b');
        expect(zodiacCompatibility(a, b), ab);
        for (final v in <int>[ab.love, ab.fun, ab.friendship]) {
          expect(v, inInclusiveRange(30, 99), reason: '$a/$b');
        }
      }
    }
  });

  test('one element scores above a clashing one', () {
    // Aries and Leo are both fire; Aries and Cancer are fire and water.
    expect(
      zodiacCompatibility('aries', 'leo')!.love,
      greaterThan(zodiacCompatibility('aries', 'cancer')!.love),
    );
  });
}
