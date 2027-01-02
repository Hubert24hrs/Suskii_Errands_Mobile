// The stand-in server of the ID form (src/mocks/repos/providerKyc.ts) answers as `submit_identity` and its
// neighbours do: what supabase/tests/database/186_id_in_one_form_test.sql pins, asked of the mock. And
// whatever the page would send next from any state is something the server takes.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { MockMediaUploadRepository } = await import('../src/mocks/repos/provider.ts');
const { MockProviderKycRepository } = await import('../src/mocks/repos/providerKyc.ts');
const { simulateIsProviderAge, simulateLegalName } = await import('../src/mocks/identityRules.ts');
const { newIdempotencyKey } = await import('../src/lib/idempotency.ts');
const { idState, needsHandOver } = await import('../src/lib/idState.ts');

let db;
let kyc;
beforeEach(() => {
  Object.assign(mockBehavior, { latencyMs: 0, currentUserId: 'user-chidi', answersLost: false, idDetailsAsked: false });
  db = createMockDatabase();
  kyc = new MockProviderKycRepository(db, mockBehavior);
});

const as = (userId) => (mockBehavior.currentUserId = userId);
const photo = () =>
  new MockMediaUploadRepository(db, mockBehavior).upload({ bucket: 'kyc-docs', file: new File(['x'], 'id.jpg', { type: 'image/jpeg' }) });
const send = (input, key = newIdempotencyKey()) => kyc.submitIdentity({ idType: 'nin', idNumber: '12345678901', ...input }, key);
const sendPhoto = async (uploadRef, key = newIdempotencyKey()) =>
  kyc.submitStep({ kind: 'id_document_capture', uploadRef: uploadRef ?? (await photo()) }, key);
const statuses = ({ steps }) => ['government_id', 'id_document_capture'].map((kind) => steps.find((s) => s.kind === kind).status);
const refused = (code, details) => (error) => {
  assert.deepEqual([error.code, error.details], [code, details]);
  return true;
};

test('both halves are taken, or neither', async () => {
  const sent = await send({ photoPath: await photo() });
  assert.deepEqual(statuses(sent), ['in_review', 'in_review']);
  assert.equal(sent.steps[0].idType, 'nin');
  assert.equal(needsHandOver(sent, db.countryPacks.NG), true);

  as('user-bisi');
  await assert.rejects(send({ idNumber: '12345678902', photoPath: 'user-bisi/nothing-there' }), refused('ERR_UPLOAD_NOT_FOUND'));
  await assert.rejects(send({ idNumber: '12345678902', photoPath: 'user-ada/file' }), refused('ERR_INVALID_ARGUMENT'));
  await assert.rejects(send({ idNumber: '12345678902' }), refused('ERR_INVALID_ARGUMENT', 'photo_path'));
  assert.deepEqual(statuses(await kyc.getKycProfile()), ['not_started', 'not_started']);
});

test('a refusal names the answer', async () => {
  const photoPath = await photo();
  await assert.rejects(send({ idType: 'bvn', photoPath }), refused('ERR_INVALID_ARGUMENT', 'id_type'));
  await assert.rejects(send({ idNumber: '12345', photoPath }), refused('ERR_INVALID_ARGUMENT', 'id_number'));
  await assert.rejects(send({ idType: 'passport', idNumber: 'B1234567', issuingCountry: 'XX', photoPath }), refused('ERR_INVALID_ARGUMENT', 'issuing_country'));
  as('user-keza');
  // Any length, and nothing but letters and digits.
  await send({ idType: 'national_id', idNumber: '1', photoPath: await photo() });
  await assert.rejects(send({ idType: 'national_id', idNumber: '12_34', photoPath: await photo() }), refused('ERR_INVALID_ARGUMENT', 'id_number'));
});

test('a number that somebody else has is refused, also under another card of the same register', async () => {
  await assert.rejects(send({ idNumber: '11111111111', photoPath: await photo() }), refused('ERR_IDENTITY_ALREADY_REGISTERED'));
  await send({ idNumber: '111 1111-1112', photoPath: await photo() });
  as('user-bisi');
  db.users['user-bisi'].countryCode = 'RW';
  for (const idType of ['national_id', 'resident_id', 'refugee_id']) {
    await assert.rejects(send({ idType, idNumber: '1199780012345678', photoPath: await photo() }), refused('ERR_IDENTITY_ALREADY_REGISTERED'));
  }
  // The same passport number from another country is another passport.
  await send({ idType: 'passport', idNumber: 'PC123456', issuingCountry: 'GH', photoPath: await photo() });
  as('user-keza');
  await send({ idType: 'passport', idNumber: 'PC123456', issuingCountry: 'KE', photoPath: await photo() });
  await assert.rejects(send({ idType: 'passport', idNumber: 'PC123456', issuingCountry: 'GH', photoPath: await photo() }), refused('ERR_IDENTITY_ALREADY_REGISTERED'));
});

test('a used key gives its answer again, and is refused for other answers and for the photo alone', async () => {
  const key = newIdempotencyKey();
  const photoPath = await photo();
  await send({ photoPath }, key);
  await send({ photoPath, idNumber: '1234-5678 901' }, key);
  assert.equal(db.kycProfiles['user-chidi'].steps[0].attemptCount, 1);
  await assert.rejects(send({ photoPath, idNumber: '12345678902' }, key), refused('ERR_IDEMPOTENCY_KEY_REUSED'));
  await assert.rejects(sendPhoto(photoPath, key), refused('ERR_IDEMPOTENCY_KEY_REUSED'));
  // The number is looked at before the key is.
  await assert.rejects(send({ photoPath, idNumber: '1' }, key), refused('ERR_INVALID_ARGUMENT', 'id_number'));

  // A refused call uses the key not up.
  const free = newIdempotencyKey();
  await assert.rejects(send({ idNumber: '11111111111', photoPath }, free), refused('ERR_IDENTITY_ALREADY_REGISTERED'));
  await send({ idNumber: '12345678903', photoPath }, free);
  assert.equal(db.identityDocuments['user-chidi'].number, '12345678903');
});

test('the answer can get lost on the way although it is done', async () => {
  const key = newIdempotencyKey();
  const photoPath = await photo();
  mockBehavior.answersLost = true;
  await assert.rejects(send({ photoPath }, key), refused('ERR_NETWORK'));
  mockBehavior.answersLost = false;
  assert.deepEqual(statuses(await send({ photoPath }, key)), ['in_review', 'in_review']);
  assert.equal(db.kycProfiles['user-chidi'].steps[0].attemptCount, 1);
});

test('ten forms in a day, and a refused one does not count', async () => {
  for (let i = 0; i < 10; i += 1) {
    await send({ idNumber: `1234567890${i}`, photoPath: await photo() });
    await assert.rejects(send({ idNumber: '11111111111', photoPath: await photo() }), refused(i === 9 ? 'ERR_RATE_LIMITED' : 'ERR_IDENTITY_ALREADY_REGISTERED'));
  }
  // The photo alone is no form.
  await sendPhoto();
});

test('while nobody has decided another number, another photo or another ID may take their place', async () => {
  const first = await photo();
  await send({ photoPath: first });
  const corrected = await send({ idNumber: '12345678902', photoPath: first });
  assert.deepEqual(statuses(corrected), ['in_review', 'in_review']);
  assert.equal(corrected.steps[1].attemptCount, 1);
  // Another kind brings its own photo.
  await assert.rejects(send({ idType: 'passport', idNumber: 'B1234567' }), refused('ERR_INVALID_ARGUMENT', 'photo_path'));
  assert.equal((await send({ idType: 'passport', idNumber: 'B1234567', photoPath: first })).steps[1].attemptCount, 2);
});

test('a refused number is sent again without a photo, and the photo stays', async () => {
  await send({ photoPath: await photo() });
  const after = kyc.decideStep('government_id', 'rejected', 'kycRejectMismatch');
  assert.equal(after.steps[0].idType, undefined);
  assert.equal(after.overallStatus, 'rejected');
  assert.equal(db.users['user-chidi'].providerStatus, 'rejected');
  const again = await send({ idNumber: '12345678902' });
  assert.deepEqual(statuses(again), ['in_review', 'in_review']);
  assert.equal(again.overallStatus, 'in_review');
  assert.equal(again.steps[1].attemptCount, 1);
});

// 2026-12-28: somebody sent the number alone and waited.
test('a number without its photo takes the photo alone', async () => {
  as('user-ife');
  const before = await kyc.getKycProfile();
  assert.deepEqual(statuses(before), ['in_progress', 'not_started']);
  assert.throws(() => kyc.decideStep('government_id', 'verified'), refused('ERR_KYC_INCOMPLETE'));
  assert.deepEqual(statuses(await sendPhoto()), ['in_review', 'in_review']);
  await kyc.submitForReview(newIdempotencyKey());
  assert.equal(db.users['user-ife'].providerStatus, 'pending_approval');
});

test('what is approved stays', async () => {
  await send({ photoPath: await photo() });
  kyc.decideStep('government_id', 'verified');
  // Whatever number is sent, also one that somebody else has.
  for (const idNumber of ['12345678902', '11111111111']) {
    await assert.rejects(send({ idNumber, photoPath: await photo() }), refused('ERR_KYC_STEP_INVALID'));
  }
  kyc.decideStep('id_document_capture', 'rejected', 'kycRejectDocUnreadable');
  assert.deepEqual(statuses(await send({ photoPath: await photo() })), ['verified', 'in_review']);
  const verified = kyc.decideStep('id_document_capture', 'verified');
  assert.equal(verified.overallStatus, 'verified');
  await assert.rejects(send({ photoPath: await photo() }), refused('ERR_KYC_STEP_INVALID'));
});

test('the name and the birth date are wanted only while the switch is on', async () => {
  const photoPath = await photo();
  await send({ photoPath, firstName: '', dateOfBirth: '2020-01-01' });
  assert.equal(db.identityDocuments['user-chidi'].details, undefined);
  mockBehavior.idDetailsAsked = true;
  const details = { firstName: 'Chidi', lastName: 'Eze', dateOfBirth: '1990-03-07' };
  await assert.rejects(send({ photoPath }), refused('ERR_INVALID_ARGUMENT', 'first_name'));
  await assert.rejects(send({ photoPath, ...details, lastName: 'Eze 2' }), refused('ERR_INVALID_ARGUMENT', 'last_name'));
  await assert.rejects(send({ photoPath, ...details, dateOfBirth: '2020-01-01' }), refused('ERR_INVALID_ARGUMENT', 'date_of_birth'));
  await send({ photoPath, ...details });
  assert.deepEqual(db.identityDocuments['user-chidi'].details, details);

  assert.equal(simulateLegalName("  Ngozi\u200B  O’Brien-Eze "), "Ngozi O'Brien-Eze");
  for (const none of [undefined, '', ' ', '- -', 'Eze2', 'E@', 'E'.repeat(81)]) assert.equal(simulateLegalName(none), undefined);
  assert.equal(simulateIsProviderAge('2009-01-01', '2027-01-01'), true);
  assert.equal(simulateIsProviderAge('2009-01-02', '2027-01-01'), false);
  assert.equal(simulateIsProviderAge('1926-01-01', '2027-01-01'), false);
});

const STATUSES = ['not_started', 'in_progress', 'in_review', 'verified', 'rejected', 'expired'];
const REASONS = ['kycRejectMismatch', 'kycRejectDocUnreadable', 'kycRejectDocExpired'];

test('what the page sends next is taken, from every state somebody can be in', async () => {
  let played = 0;
  for (const number of STATUSES) {
    for (const photoStatus of STATUSES.filter((status) => status !== 'in_progress')) {
      for (const reason of REASONS) {
        beforeEachState(number, photoStatus, reason);
        const id = idState(db.kycProfiles['user-chidi'], db.countryPacks.NG);
        if (id.sending === 'nothing') continue;
        // Sent as the form would: the same number where the kind stays, and a new one where it is asked.
        const idNumber = id.kindRule === 'ask' ? '12345678909' : '12345678901';
        const after =
          id.sending === 'photoOnly'
            ? await sendPhoto()
            : await send({ idNumber, photoPath: id.sending === 'numberAndPhoto' ? await photo() : undefined });
        const which = `${number}, ${photoStatus}, ${reason}: ${id.sending}`;
        assert.equal(idState(after, db.countryPacks.NG).sending, 'nothing', which);
        played += 1;
      }
    }
  }
  assert.ok(played > 60, String(played));
});

/** Puts the two halves into a state, with what the server would have on file for it. */
function beforeEachState(number, photoStatus, reason) {
  db = createMockDatabase();
  kyc = new MockProviderKycRepository(db, mockBehavior);
  as('user-chidi');
  const onFile = !['not_started', 'rejected'].includes(number);
  const steps = db.kycProfiles['user-chidi'].steps;
  Object.assign(steps[0], { status: number, idType: onFile ? 'nin' : undefined, rejectionReasonKey: number === 'rejected' ? reason : undefined });
  Object.assign(steps[1], { status: photoStatus, rejectionReasonKey: photoStatus === 'rejected' ? reason : undefined });
  if (onFile) {
    db.identityDocuments['user-chidi'] = { idType: 'nin', number: '12345678901', issuingCountry: 'NG', issuingCountryGiven: false, accountCountry: 'NG' };
  }
}
