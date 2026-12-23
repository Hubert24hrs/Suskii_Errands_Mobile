// Signing up with an email that already has an account (2026-12-23): the server refused it by name,
// and the page answered "Something went wrong. Please try again." for good.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseAuthRepository } = await import('../src/lib/supabase/authRepository.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');

/** The sign-up form against a server that gives this answer. */
function signUpAnswered(error) {
  const asked = [];
  const repository = new SupabaseAuthRepository(
    new SupabaseGateway({
      auth: {
        signUp: async (form) => {
          asked.push(form.email);
          return { data: { user: null, session: null }, error };
        },
      },
    }),
  );
  return { asked, signUp: () => repository.signUpWithPassword(' ada@example.test ', 'a long password') };
}

test('an email that already has an account goes on to the code page like a new one', async () => {
  const { signUp, asked } = signUpAnswered({ status: 422, code: 'user_already_exists', message: 'User already registered' });
  await signUp();
  assert.deepEqual(asked, ['ada@example.test']);
});

test('any other refusal is still said', async () => {
  const { signUp } = signUpAnswered({ status: 429, code: 'over_email_send_rate_limit', message: 'email rate limit exceeded' });
  await assert.rejects(signUp(), (error) => typeof error.code === 'string' && error.code.startsWith('ERR_'));
});
