// Nobody checks a face for Suskii yet. With a real server the site has no such check and says so, as the
// app does (apps/mobile/test/features/face_check_test.dart).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseVerificationRepository } = await import('../src/lib/supabase/verificationRepository.ts');

test('with a real server no face is ever "checked", and no number is asked for afterwards', async () => {
  const sent = [];
  const checks = new SupabaseVerificationRepository({ rpc: async (fn) => void sent.push(fn) });
  const unavailable = { code: 'ERR_FEATURE_UNAVAILABLE' };
  await assert.rejects(checks.startLivenessSession(), unavailable);
  await assert.rejects(checks.captureLiveness('any'), unavailable);
  await assert.rejects(checks.submitIdLookup('any', 'nin', '12345678901', 'key'), unavailable);
  assert.deepEqual(sent, []);
});

test('the stand-in is for a build without a server', async () => {
  const { faceCheckAvailable, supabaseGateway } = await import('../src/lib/repositories.ts');
  assert.equal(supabaseGateway, null);
  assert.equal(faceCheckAvailable, true);
});
