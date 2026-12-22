// Unit tests for what Supabase's own error codes become. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { consoleCode } from '../src/lib/supabase/errorCodes.ts';

test('a wrong password says so, and does not ask the person to sign in', () => {
  assert.equal(consoleCode('invalid_credentials'), 'ERR_INVALID_CREDENTIALS');
  assert.match(dict.errors.ERR_INVALID_CREDENTIALS, /password is not right/);
});

test('a session that ended still sends the person to the sign-in page', () => {
  for (const code of ['session_expired', 'session_not_found', 'user_not_found', 'PGRST301', '401']) {
    assert.equal(consoleCode(code), 'ERR_UNAUTHENTICATED', code);
  }
});

test('every code it answers has its own words', () => {
  const codes = ['42501', 'user_banned', 'invalid_credentials', 'session_expired',
    'mfa_verification_failed', 'over_request_rate_limit', 'captcha_failed'];
  for (const code of codes) assert.ok(dict.errors[consoleCode(code)], code);
  assert.equal(consoleCode('something_new'), undefined);
  assert.equal(consoleCode(''), undefined);
});
