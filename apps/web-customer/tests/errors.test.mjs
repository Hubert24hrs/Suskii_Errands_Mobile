// What the website says when something is refused or cannot be reached. The words are the real
// dictionary's; the failures are in the shapes supabase-js gives them.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';

import './support/site.mjs';

const { AppError, ErrorCodes } = await import('../src/mocks/errors.ts');
const { mapSupabaseError } = await import('../src/lib/supabase/errors.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { errorText } = await import('../src/lib/errorText.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

const GENERAL = 'Something went wrong. Please try again.';
const says = (error) => errorText(en, mapSupabaseError(error));
/** As PostgREST answers a `raise exception`. */
const raised = (code) => ({ code: 'P0001', message: code, details: null, hint: null });

// C17 and S10 (2026-12-22): each of these read "Something went wrong. Please try again."
test('a refusal says what was wrong, not to try again', () => {
  for (const code of [
    'ERR_CONTENT_NOT_ALLOWED',
    'ERR_BLOCKED',
    'ERR_SELF_DEALING_BLOCKED',
    'ERR_RATING_WINDOW_CLOSED',
    'ERR_DISPUTE_ALREADY_OPEN',
    'ERR_DISPUTE_WINDOW_CLOSED',
    'ERR_PROVIDER_SUSPENDED',
    'ERR_CATEGORY_NOT_FOUND',
    'ERR_OFFER_NOT_FOUND',
    'ERR_TICKET_CLOSED',
    'ERR_TRUSTED_CONTACT_LIMIT',
    'ERR_SAVED_PLACE_LIMIT',
    'ERR_COUNTRY_DISABLED',
    'ERR_PROFILE_NOT_FOUND',
    'ERR_VERIFICATION_FAILED',
    'ERR_VERIFICATION_REJECTED',
    'ERR_FORCE_UPDATE_REQUIRED',
    'ERR_MEET_UNAVAILABLE',
    'ERR_MEET_SUSPENDED',
    'ERR_PAYOUT_ACCOUNT_ON_HOLD',
    'ERR_REAUTH_REQUIRED',
  ]) {
    assert.ok(code in en.errors, `${code} has no words`);
    assert.notEqual(says(raised(code)), GENERAL, code);
  }
  assert.equal(
    says(raised('ERR_CONTENT_NOT_ALLOWED')),
    "That isn't allowed by our community rules. Change what you wrote and try again.",
  );
});

test('an error that is not one of ours says so, and keeps the code it came with', () => {
  for (const code of ['22P02', '22P05', '22003', '57014', 'PGRST202']) {
    const error = mapSupabaseError({ code, message: 'invalid input syntax', details: 'x', hint: null });
    assert.deepEqual([error.code, error.details], ['ERR_UNKNOWN', code]);
    assert.equal(errorText(en, error), GENERAL);
  }
  assert.equal(mapSupabaseError({ message: '<html>502 Bad Gateway</html>' }).details, undefined);
});

test('every code the site itself names has words', () => {
  const without = Object.values(ErrorCodes).filter((code) => !(code in en.errors));
  assert.deepEqual(without, []);
});

test('so does every refusal the contract lists for the calls the site makes', () => {
  const here = new URL('../src/lib/supabase/', import.meta.url);
  const called = new Set(
    readdirSync(here).flatMap((file) =>
      [...readFileSync(new URL(file, here), 'utf8').matchAll(/rpc\(\s*'([a-z_0-9]+)'/g)].map((m) => m[1]),
    ),
  );
  const catalogue = JSON.parse(
    readFileSync(new URL('../../../contracts/v1/rpc-catalog/index.json', import.meta.url), 'utf8'),
  );
  const raisedByThem = catalogue.functions
    .filter((fn) => called.has(fn.name))
    .flatMap((fn) => fn.errors.map((code) => [fn.name, code]));
  assert.ok(raisedByThem.length > 100, 'the contract was not read');
  assert.deepEqual(
    raisedByThem.filter(([, code]) => code !== 'ERR_INTERNAL' && says(raised(code)) === GENERAL),
    [],
  );
});

test('something that is gone says so, whatever its code; the unknown stays general', () => {
  assert.equal(says(raised('ERR_SAVED_PLACE_NOT_FOUND')), 'We could not find that. It may have been removed or closed.');
  assert.equal(says(raised('ERR_AUDIT_APPEND_ONLY')), GENERAL);
  assert.equal(errorText(en, new Error('anything')), GENERAL);
});

test('a second code asked for too soon says to wait', () => {
  for (const code of ['over_email_send_rate_limit', 'over_request_rate_limit']) {
    assert.equal(says({ name: 'AuthApiError', status: 429, code, message: 'rate limit' }), 'Too many attempts. Wait a minute and try again.');
  }
});

// S4 and S6 (2026-12-22), as auth-js gives them.
test('a code past its time says to ask for a new one', () => {
  assert.equal(
    says({ name: 'AuthApiError', status: 403, code: 'otp_expired', message: 'Token has expired or is invalid' }),
    'That code is not correct or has expired. Ask for a new one.',
  );
});

test('a staff account behind an authenticator says how its password is changed', () => {
  assert.equal(
    says({ name: 'AuthApiError', status: 401, code: 'insufficient_aal', message: 'AAL2 session is required to update email or password when MFA is enabled.' }),
    'This is a staff account. The Suskii team resets its password, so please ask them. It cannot be changed here.',
  );
});

test('the password somebody already has is not called too weak', () => {
  assert.equal(
    says({ name: 'AuthApiError', status: 422, code: 'same_password', message: 'New password should be different from the old password.' }),
    'That is already your password. Choose a different one, or go back to sign in.',
  );
});

test('the sign-in service is worded as the contract maps it', () => {
  const { mapping } = JSON.parse(
    readFileSync(new URL('../../../contracts/v1/error-codes/auth-mapping.json', import.meta.url), 'utf8'),
  );
  const own = {
    captcha_failed: 'ERR_CAPTCHA_FAILED',
    // The app's names for these two (1.6.0 build 39).
    same_password: 'ERR_SAME_PASSWORD',
    insufficient_aal: 'ERR_SECOND_FACTOR_REQUIRED',
  };
  for (const [code, expected] of Object.entries({ ...mapping, ...own })) {
    assert.equal(mapSupabaseError({ name: 'AuthApiError', status: 400, code, message: code }).code, expected, code);
  }
});

const NO_CONNECTION = 'No connection. Check your network and try again.';

test('a lost connection is named, in each shape supabase-js gives it', () => {
  for (const [from, error] of Object.entries({
    'a browser fetch': new TypeError('Failed to fetch'),
    'postgrest-js in Chrome': { message: 'TypeError: Failed to fetch', details: '', hint: '', code: '' },
    'postgrest-js in Firefox': {
      message: 'TypeError: NetworkError when attempting to fetch resource.', details: '', hint: '', code: '',
    },
    'postgrest-js in Safari': { message: 'TypeError: Load failed', details: '', hint: '', code: '' },
    'auth-js': { name: 'AuthRetryableFetchError', status: 0, code: undefined, message: 'Failed to fetch' },
    'storage-js': {
      name: 'StorageUnknownError',
      __isStorageError: true,
      message: 'Load failed',
      originalError: new TypeError('Load failed'),
    },
  })) {
    assert.equal(says(error), NO_CONNECTION, from);
  }
});

test('an email the mail service refused says so, and names the other way in', () => {
  for (const message of ['Error sending confirmation email', 'Error sending recovery email']) {
    assert.equal(
      says({ name: 'AuthRetryableFetchError', status: 500, code: undefined, message }),
      "We can't send emails right now. Continue with Google, or try again later.",
    );
  }
});

test('a server that answers badly is not a lost connection', () => {
  assert.equal(says({ name: 'AuthRetryableFetchError', status: 503, code: undefined, message: 'HTTP 503' }), GENERAL);
  assert.equal(says({ code: '57014', message: 'canceling statement due to statement timeout' }), GENERAL);
});

test('a payment started offline says so, and one the function refused keeps its reason', async () => {
  const call = (error) =>
    new SupabaseGateway({ functions: { invoke: async () => ({ data: null, error }) } }).invokeFunction('payments-client', {});
  const offline = Object.assign(new Error('Failed to send a request to the Edge Function'), {
    name: 'FunctionsFetchError',
    context: new TypeError('Failed to fetch'),
  });
  await assert.rejects(call(offline), { code: 'ERR_NETWORK' });
  const refused = Object.assign(new Error('Edge Function returned a non-2xx status code'), {
    name: 'FunctionsHttpError',
    context: new Response(JSON.stringify({ error: { code: 'ERR_PAYMENT_NOT_FOUND' } }), { status: 404 }),
  });
  await assert.rejects(call(refused), { code: 'ERR_PAYMENT_NOT_FOUND' });
  const crashed = Object.assign(new Error('Edge Function returned a non-2xx status code'), {
    name: 'FunctionsHttpError',
    context: new Response('Internal Server Error', { status: 500 }),
  });
  await assert.rejects(call(crashed), { code: 'ERR_UNKNOWN' });
});

test('AppError passes through as it is', () => {
  const error = new AppError(ErrorCodes.chatClosed);
  assert.equal(mapSupabaseError(error), error);
});
