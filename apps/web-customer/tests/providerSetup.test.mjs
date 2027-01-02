// What a provider saved, where their jobs are looked for, and the PINs at the door.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const { jobsPlace } = await import('../src/lib/jobsPlace.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseProviderKycRepository, kycStepFromProfileRow } = await import(
  '../src/lib/supabase/providerKycRepository.ts'
);
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { MockProviderJobRepository } = await import('../src/mocks/repos/provider.ts');
const { MockProviderKycRepository } = await import('../src/mocks/repos/providerKyc.ts');
const { MockJobProgressRepository } = await import('../src/mocks/repos/jobs.ts');
const { openPins } = await import('../src/app/[locale]/(app)/requests/_shared.ts');

beforeEach(() => {
  mockBehavior.latencyMs = 0;
  mockBehavior.currentUserId = 'user-ada';
});

// V9 (2026-12-22): the server centres Nigeria's states on their capitals.
test('the place jobs are looked for without a position is named as the server takes it', () => {
  assert.equal(jobsPlace(en, 'NG', { code: 'delta', name: 'Delta' }), 'the capital of Delta');
  assert.equal(jobsPlace(en, 'NG', { code: 'lagos', name: 'Lagos' }), 'the centre of Lagos');
  assert.equal(jobsPlace(en, 'NG', { code: 'abuja', name: 'FCT (Abuja)' }), 'the centre of FCT (Abuja)');
  assert.equal(jobsPlace(en, 'RW', { code: 'gasabo', name: 'Gasabo (Kigali)' }), 'the centre of Gasabo (Kigali)');
  assert.equal(jobsPlace(en, 'NG', undefined), 'the centre of the area you chose');
});

test('the saved states come oldest first, all of them', async () => {
  const gateway = new SupabaseGateway({});
  const reads = {};
  gateway.currentAuthUserId = async () => 'me';
  gateway.rpc = async () => [];
  gateway.selectSingle = async () => ({ kind: 'individual', vehicle_type: 'motorcycle' });
  gateway.selectList = async (table, _columns, options = {}) => {
    reads[table] = options;
    return {
      provider_services: [],
      provider_service_areas: [{ city_id: 'city-delta' }, { city_id: 'city-abia' }],
      cities: [
        { id: 'city-abia', code: 'abia' },
        { id: 'city-delta', code: 'delta' },
      ],
    }[table];
  };
  const profile = await new SupabaseProviderKycRepository(gateway).getKycProfile();
  assert.deepEqual(profile.serviceAreaIds, ['delta', 'abia']);
  assert.deepEqual(reads.provider_service_areas, { orderBy: 'created_at', ascending: true });
});

test('a step says whether the country asks for it', () => {
  const read = (more) => kycStepFromProfileRow({ kind: 'police_clearance', status: 'expired', ...more }).required;
  assert.equal(read({ required: false }), false);
  assert.equal(read({ required: true }), true);
  // A server that does not say lists only what it asks for.
  assert.equal(read({}), true);
});

// V14: `provider_profiles_identity_lock` refuses another vehicle once the services are written.
test('the mock keeps an approved vehicle, and a saved one when none is sent', async () => {
  const db = createMockDatabase();
  const kyc = new MockProviderKycRepository(db, mockBehavior);
  const states = db.kycProfiles['user-ada'].serviceAreaIds;
  const input = { kind: 'individual', serviceCategoryIds: ['shopping'], serviceAreaIds: states };
  await assert.rejects(kyc.saveOnboarding({ ...input, vehicleType: 'car' }, 'k-1'), { code: 'ERR_INVALID_ARGUMENT' });
  assert.deepEqual(db.kycProfiles['user-ada'].serviceCategoryIds, ['shopping']);
  assert.equal((await kyc.saveOnboarding(input, 'k-2')).vehicleType, 'motorcycle');
});

// V15: five wrong tries end a PIN, and the customer's next one starts the count over.
test('a PIN the customer asks for again is another one, with its tries back', async () => {
  const db = createMockDatabase();
  const provider = new MockProviderJobRepository(db, mockBehavior);
  const customer = new MockJobProgressRepository(db, mockBehavior);
  const as = (id, run) => {
    mockBehavior.currentUserId = id;
    return run();
  };
  const job = db.requests['job-p2'];
  assert.equal(job.status, 'arrived');
  await assert.rejects(as('user-ada', () => customer.revealHandoverPin(job.id, 'pickup')), {
    code: 'ERR_REQUEST_NOT_FOUND',
  });

  const first = await as(job.customerId, () => customer.revealHandoverPin(job.id, 'pickup'));
  for (const left of [4, 3, 2, 1, 0]) {
    const answer = await as('user-ada', () => provider.verifyHandoverPin(job.id, '111111', 'pickup', `wrong-${left}`));
    assert.deepEqual([answer.verified, answer.attemptsRemaining], [false, left]);
  }
  await assert.rejects(
    as('user-ada', () => provider.verifyHandoverPin(job.id, first, 'pickup', 'right-too-late')),
    { code: 'ERR_PIN_ATTEMPTS_EXCEEDED' },
  );

  const second = await as(job.customerId, () => customer.revealHandoverPin(job.id, 'pickup'));
  assert.notEqual(second, first);
  assert.match(second, /^\d{6}$/);
  const old = await as('user-ada', () => provider.verifyHandoverPin(job.id, first, 'pickup', 'old-pin'));
  assert.deepEqual([old.verified, old.attemptsRemaining], [false, 4]);
  const right = await as('user-ada', () => provider.verifyHandoverPin(job.id, second, 'pickup', 'new-pin'));
  assert.deepEqual([right.verified, right.status], [true, 'in_progress']);
});

test('a PIN is offered while the server gives one, the pickup PIN until the work starts', () => {
  const destination = { label: 'Yaba' };
  const kinds = (status, to) => openPins({ status, destination: to });
  for (const status of ['assigned', 'en_route', 'arrived']) {
    assert.deepEqual(kinds(status, destination), ['pickup', 'delivery']);
    assert.deepEqual(kinds(status), ['pickup']);
  }
  assert.deepEqual(kinds('in_progress', destination), ['delivery']);
  assert.deepEqual(kinds('in_progress'), []);
  for (const status of ['paid_held', 'completed_by_provider', 'confirmed']) {
    assert.deepEqual(kinds(status, destination), []);
  }
});
