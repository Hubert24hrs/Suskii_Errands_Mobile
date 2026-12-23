// Unit tests for turning away an account that is not staff. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { admitStaff } from '../src/lib/supabase/staffDoor.ts';

function fakeAuth() {
  const calls = [];
  return { calls, signOut: async (...args) => void calls.push(args) };
}

test('a customer who tries the console is signed out of the console only', async () => {
  const auth = fakeAuth();
  assert.equal(await admitStaff(auth, []), false);
  // With no scope the library ends every session of the account, the phone's too.
  assert.deepEqual(auth.calls, [[{ scope: 'local' }]]);
});

test('staff go on to their code, signed in', async () => {
  const auth = fakeAuth();
  assert.equal(await admitStaff(auth, ['support_agent']), true);
  assert.deepEqual(auth.calls, []);
});
