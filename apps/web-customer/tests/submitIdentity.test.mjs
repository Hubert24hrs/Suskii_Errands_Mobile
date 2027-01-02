// What goes over the wire when an ID is sent, and what comes back of a refusal
// (src/lib/supabase/providerKycRepository.ts, through the real gateway).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseProviderKycRepository } = await import('../src/lib/supabase/providerKycRepository.ts');
const { IDENTITY_FIELDS, identityFieldOf } = await import('../src/lib/idForm.ts');
const { idState } = await import('../src/lib/idState.ts');

const KEY = '0199e0a0-0000-7000-8000-000000000001';
const STEPS = [
  { kind: 'government_id', status: 'in_progress', required: true, overall_status: 'unverified', id_type: 'nin' },
  { kind: 'id_document_capture', status: 'not_started', required: true, overall_status: 'unverified', id_type: null },
];

/** A signed-in person's repository over a client that answers as PostgREST does. */
function repository(refusal) {
  const calls = [];
  const rows = Promise.resolve({ data: [], error: null });
  const table = { select: () => table, eq: () => table, order: () => rows, maybeSingle: async () => ({ data: null, error: null }), then: (...then) => rows.then(...then) };
  const client = {
    auth: { getSession: async () => ({ data: { session: { user: { id: 'me' } } } }) },
    from: () => table,
    rpc: async (fn, args) => {
      calls.push([fn, args]);
      if (fn === 'get_my_kyc_profile') return { data: STEPS, error: null };
      return refusal ? { data: null, error: refusal } : { data: {}, error: null };
    },
  };
  return { calls, kyc: new SupabaseProviderKycRepository(new SupabaseGateway(client)) };
}

test('the whole form goes in one call, every answer under its name', async () => {
  const { calls, kyc } = repository();
  await kyc.submitIdentity(
    {
      idType: 'passport',
      idNumber: 'B12345678',
      photoPath: 'me/id.jpg',
      issuingCountry: 'GH',
      firstName: 'Ada',
      lastName: 'Obi',
      dateOfBirth: '1990-03-07',
    },
    KEY,
  );
  assert.deepEqual(calls, [
    [
      'submit_identity',
      {
        p_idempotency_key: KEY,
        p_id_type: 'passport',
        p_id_number: 'B12345678',
        p_photo_path: 'me/id.jpg',
        p_first_name: 'Ada',
        p_last_name: 'Obi',
        p_date_of_birth: '1990-03-07',
        p_issuing_country: 'GH',
      },
    ],
    // By name: an applicant is in customer mode.
    ['get_my_kyc_profile', { p_mode: 'provider' }],
  ]);
});

test('what is not there is left out, and never sent empty', async () => {
  for (const nothing of [{}, { photoPath: undefined }, { photoPath: '', issuingCountry: ' ', firstName: '', lastName: ' ', dateOfBirth: '' }]) {
    const { calls, kyc } = repository();
    await kyc.submitIdentity({ idType: 'nin', idNumber: '12345678901', ...nothing }, KEY);
    assert.deepEqual(calls[0], ['submit_identity', { p_idempotency_key: KEY, p_id_type: 'nin', p_id_number: '12345678901' }]);
  }
});

test('the photo alone goes to the step of the photo', async () => {
  const { calls, kyc } = repository();
  await kyc.submitStep({ kind: 'id_document_capture', uploadRef: 'me/id.jpg' }, KEY);
  assert.deepEqual(calls[0], [
    'submit_kyc_step',
    { p_idempotency_key: KEY, p_kind: 'id_document_capture', p_upload_refs: ['me/id.jpg'] },
  ]);
});

test('the kind of ID on file comes with the number, and says whose photo is missing', async () => {
  const profile = await repository().kyc.getKycProfile();
  assert.deepEqual(profile.steps.map(({ kind, idType }) => [kind, idType]), [
    ['government_id', 'nin'],
    ['id_document_capture', undefined],
  ]);
  const id = idState(profile);
  assert.deepEqual([id.stage, id.sending, id.idType], ['photoMissing', 'photoOnly', 'nin']);
});

test('a refusal names the answer it is about', async () => {
  const refusedWith = async (error) => {
    try {
      await repository(error).kyc.submitIdentity({ idType: 'nin', idNumber: '1' }, KEY);
    } catch (refused) {
      return refused;
    }
    return assert.fail('not refused');
  };
  for (const field of IDENTITY_FIELDS) {
    const refused = await refusedWith({ code: '22023', message: 'ERR_INVALID_ARGUMENT', details: field, hint: null });
    assert.equal(identityFieldOf(refused), field);
  }
  // A file in another folder.
  const other = await refusedWith({ code: '22023', message: 'ERR_INVALID_ARGUMENT', details: null, hint: null });
  assert.deepEqual([other.code, identityFieldOf(other)], ['ERR_INVALID_ARGUMENT', undefined]);
  for (const code of ['ERR_IDEMPOTENCY_KEY_REUSED', 'ERR_RATE_LIMITED', 'ERR_KYC_STEP_INVALID', 'ERR_IDENTITY_ALREADY_REGISTERED']) {
    assert.equal((await refusedWith({ code: 'P0001', message: code, details: null })).code, code);
  }
  // Waiting for a call before it took longer than the database allows.
  assert.equal((await refusedWith({ code: '57014', message: 'canceling statement due to statement timeout', details: null })).code, 'ERR_UNKNOWN');
});
