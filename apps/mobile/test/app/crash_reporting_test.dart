import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:suskii_mobile/app/crash_reporting.dart';

void main() {
  test('quoted values are blanked; the message, codes and SQLSTATE stay', () {
    expect(
      scrubErrorText(
        'ERR_INVALID_INPUT: invalid input syntax for type uuid: '
        '"ada@example.com" (22P02)',
      ),
      'ERR_INVALID_INPUT: invalid input syntax for type uuid: "…" (22P02)',
    );
    expect(scrubErrorText('ERR_PIN_INVALID'), 'ERR_PIN_INVALID');
    expect(scrubErrorText('two "a" and "b c"'), 'two "…" and "…"');
    expect(scrubErrorText(null), isNull);
  });

  test('an event leaves with no identity and no quoted values', () {
    final event = SentryEvent(
      user: SentryUser(id: 'user-1', email: 'ada@example.com'),
      serverName: 'handset',
      message: SentryMessage(
        'Lookup failed for "Ada Obi"',
        template: 'Lookup failed for %s',
        params: <Object>['Ada Obi'],
      ),
      exceptions: <SentryException>[
        SentryException(
          type: 'PostgrestException',
          value:
              'duplicate key value violates unique constraint '
              '"profiles_phone_key" (23505): "+2348012345678"',
        ),
      ],
    );
    final scrubbed = scrubEvent(event, Hint())!;
    expect(scrubbed.user, isNull);
    expect(scrubbed.serverName, isNull);
    final text = scrubbed.exceptions!.single.value!;
    expect(text, contains('23505'));
    expect(text, contains('duplicate key value'));
    expect(text, isNot(contains('+2348012345678')));
    expect(scrubbed.message!.formatted, 'Lookup failed for "…"');
    expect(scrubbed.message!.params, isNull);
  });
}
