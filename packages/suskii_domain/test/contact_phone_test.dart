import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The rule the app and the website share for a typed mobile number (OD-79).
void main() {
  group('mobileNumberToE164', () {
    String? e164(String input, String dialCode) =>
        mobileNumberToE164(input, dialCode: dialCode);

    test('a Nigerian number typed nationally loses one trunk 0', () {
      expect(e164('08031234567', '234'), '+2348031234567');
      expect(e164('0803 123 4567', '+234'), '+2348031234567');
      expect(e164('8031234567', '234'), '+2348031234567');
    });

    test('spaces, dots, dashes and brackets are ignored', () {
      expect(e164('(0803) 123-4567', '234'), '+2348031234567');
      expect(e164('0803.123.4567', '234'), '+2348031234567');
      expect(e164(' +234 (803) 123-4567 ', '250'), '+2348031234567');
    });

    test('a leading + is already international; 00 stands for +', () {
      expect(e164('+2348031234567', '250'), '+2348031234567');
      expect(e164('002348031234567', '250'), '+2348031234567');
      expect(e164('00250781234567', '234'), '+250781234567');
    });

    test('a Rwandan number has nine digits after +250', () {
      expect(e164('0781234567', '250'), '+250781234567');
      expect(e164('781 234 567', '+250'), '+250781234567');
      expect(e164('+250 781 234 567', '234'), '+250781234567');
      expect(e164('078123456', '250'), isNull);
      expect(e164('07812345678', '250'), isNull);
      expect(e164('+25078123456', '234'), isNull);
    });

    test('a Nigerian number has exactly ten digits after +234', () {
      expect(e164('0803123456', '234'), isNull);
      expect(e164('080312345678', '234'), isNull);
      expect(e164('+23480312345678', '234'), isNull);
      // A trunk 0 written after +234 is not dropped.
      expect(e164('+234 0803 123 4567', '234'), isNull);
    });

    // Ten digits since 31 January 2021, the 0 among them. Without it the
    // number saved was somebody else's or nobody's.
    test('an Ivorian number keeps its 0 after +225', () {
      expect(e164('07 01 23 45 67', '225'), '+2250701234567');
      expect(e164('0501234567', '+225'), '+2250501234567');
      expect(e164('+225 07 01 23 45 67', '234'), '+2250701234567');
      expect(e164('701234567', '225'), isNull);
      expect(e164('+225701234567', '225'), isNull);
    });

    test('another chosen code takes 6 to 12 digits after it', () {
      expect(e164('024 123 4567', '233'), '+233241234567');
      expect(e164('0123456', '233'), '+233123456');
      expect(e164('0123456789012', '233'), '+233123456789012');
      expect(e164('012345', '233'), isNull);
      expect(e164('01234567890123', '233'), isNull);
      expect(e164('1234567890123', '233'), isNull);
    });

    test('another code typed with + is held to what the server accepts', () {
      expect(e164('+44 7911 123456', '234'), '+447911123456');
      expect(e164('+1234567', '234'), '+1234567');
      expect(e164('+123456', '234'), isNull);
      expect(e164('+4479111234567890', '234'), isNull);
    });

    test('anything else is not a number', () {
      expect(e164('', '234'), isNull);
      expect(e164('0', '234'), isNull);
      expect(e164('0803 ABC 4567', '234'), isNull);
      expect(e164('++2348031234567', '234'), isNull);
      expect(e164('0803+1234567', '234'), isNull);
      expect(e164('+0803 123 4567', '234'), isNull);
      expect(e164('08031234567', ''), isNull);
      expect(e164('08031234567', 'NG'), isNull);
    });
  });

  group('AppUser.hasContactPhone', () {
    final user = AppUser(
      id: 'u1',
      displayName: 'Ada',
      countryCode: 'NG',
      preferredLanguage: 'en',
      activeMode: UserMode.customer,
      customerVerification: VerificationStatus.unverified,
      providerVerification: VerificationStatus.unverified,
      trustLevel: TrustLevel.new_,
      createdAt: DateTime.utc(2026, 12, 21),
    );

    test('defaults to true, so nothing that predates the question is held', () {
      expect(user.hasContactPhone, isTrue);
      final json = user.toJson()..remove('hasContactPhone');
      expect(AppUser.fromJson(json).hasContactPhone, isTrue);
    });

    test('false survives a round trip', () {
      final without = user.copyWith(hasContactPhone: false);
      expect(AppUser.fromJson(without.toJson()).hasContactPhone, isFalse);
    });
  });

  test('ContactPhone compares by value', () {
    final at = DateTime.utc(2026, 12, 21, 9);
    expect(
      ContactPhone(masked: '+234••••••4567', verified: false, setAt: at),
      ContactPhone(masked: '+234••••••4567', verified: false, setAt: at),
    );
    expect(
      ContactPhone(masked: '+234••••••4567', verified: true, setAt: at),
      isNot(ContactPhone(masked: '+234••••••4567', verified: false, setAt: at)),
    );
  });
}
