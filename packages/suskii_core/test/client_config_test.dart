import 'dart:convert';

import 'package:suskii_core/suskii_core.dart';
import 'package:test/test.dart';

/// A JWT-shaped key with [claims] as its payload, unpadded as JWTs are.
String _jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part(claims)}.c2ln';
}

void main() {
  group('clientKeyProblem', () {
    test('refuses a secret key', () {
      expect(clientKeyProblem('sb_secret_abc123'), isNotNull);
      expect(clientKeyProblem('  sb_secret_abc123 '), isNotNull);
    });

    // The server's own key is a JWT made out for a role other than anon.
    test('refuses a JWT made out for any role but anon', () {
      for (final role in <String>['authenticated', 'supabase_admin']) {
        expect(
          clientKeyProblem(_jwt(<String, Object?>{'role': role})),
          isNotNull,
          reason: role,
        );
      }
    });

    test('decodes a payload whose length is not a multiple of four', () {
      // Unpadded base64url, as JWTs are: normalize must restore the padding
      // or the decode throws and the guard would wave the key through.
      final lengths = <int>{};
      for (final filler in <String>['', 'a', 'ab', 'abc']) {
        final key = _jwt(<String, Object?>{
          'role': 'supabase_admin',
          'x': filler,
        });
        lengths.add(key.split('.')[1].length % 4);
        expect(clientKeyProblem(key), isNotNull, reason: filler);
      }
      // Every residue but 1 (which base64 cannot produce) was exercised.
      expect(lengths, containsAll(<int>[0, 2, 3]));
    });

    test('accepts the publishable and anon keys', () {
      expect(clientKeyProblem('sb_publishable_abc123'), isNull);
      expect(clientKeyProblem(_jwt(<String, Object?>{'role': 'anon'})), isNull);
    });

    test('lets through what it cannot read rather than refusing', () {
      expect(clientKeyProblem(''), isNull);
      expect(clientKeyProblem('a.b.c'), isNull);
      expect(clientKeyProblem('not-a-key'), isNull);
      expect(clientKeyProblem(_jwt(<String, Object?>{'iss': 'x'})), isNull);
      expect(
        clientKeyProblem('x.${base64Url.encode(utf8.encode('[1]'))}.y'),
        isNull,
      );
    });

    test('never repeats the key it was given', () {
      expect(clientKeyProblem('sb_secret_abc123'), isNot(contains('abc123')));
      final jwt = _jwt(<String, Object?>{'role': 'supabase_admin'});
      expect(clientKeyProblem(jwt), isNot(contains('supabase_admin')));
    });
  });

  group('referralShareLink', () {
    test('points at the public website with the code in the link', () {
      expect(
        referralShareLink('ADA-7K2'),
        'https://suskiierrand.com/en/referrals?code=ADA-7K2',
      );
    });

    test('uses a configured https origin', () {
      expect(
        referralShareLink('ADA-7K2', origin: 'https://staging.example.com/x'),
        'https://staging.example.com/en/referrals?code=ADA-7K2',
      );
    });

    test('falls back to the default site for anything but https', () {
      for (final origin in <String>['http://example.com', 'example.com', '']) {
        expect(
          referralShareLink('ADA-7K2', origin: origin),
          startsWith('https://suskiierrand.com/'),
          reason: origin,
        );
      }
    });

    test('encodes the code', () {
      expect(
        referralShareLink('A B&C'),
        'https://suskiierrand.com/en/referrals?code=A+B%26C',
      );
    });
  });

  group('referralCodeFrom', () {
    test('takes a code however it was typed', () {
      for (final typed in <String>[
        'ADAK7M2Q',
        'adak7m2q',
        ' ada k7m 2q ',
        'ADAK\u00a07M2Q\n',
      ]) {
        expect(referralCodeFrom(typed), 'ADAK7M2Q', reason: typed);
      }
    });

    test('takes it out of a link, or a message with the link in it', () {
      for (final typed in <String>[
        referralShareLink('ADAK7M2Q'),
        referralShareLink('ADAK7M2Q', origin: 'https://staging.example.com'),
        'https://suskiierrand.com/fr/referrals?from=sms&code=adak7m2q#top',
        'Join me on Suskii: ${referralShareLink('ADAK7M2Q')}. See you there',
      ]) {
        expect(referralCodeFrom(typed), 'ADAK7M2Q', reason: typed);
      }
    });

    test('and nothing out of anything else', () {
      for (final typed in <String>[
        '',
        '   ',
        'ADAK7M2',
        'ADAK7M2QX',
        // Letters and digits no code has: I, O, 0 and 1.
        'ADAK7M2I',
        'ADAK7M20',
        'ADA-7M2Q',
        'my friend Ada',
        'https://suskiierrand.com/en/referrals',
        'https://suskiierrand.com/en/referrals?code=',
      ]) {
        expect(referralCodeFrom(typed), isNull, reason: typed);
      }
    });
  });
}
