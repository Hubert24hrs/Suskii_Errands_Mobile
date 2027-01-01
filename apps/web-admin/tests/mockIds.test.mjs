// The demo's stand-in for the server refuses what the server refuses, so that the demo and the browser
// tests show what an officer really meets. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/console.mjs';

const mocks = await import('../src/mocks/repositories.ts');
const { refuseIdHalf, takeIdHalfBack } = await import('../src/lib/idDecisions.ts');
const { idCaseRows } = await import('../src/lib/idCase.ts');
Object.assign(mocks.mockBehavior, { latencyMs: 0 });

let db, ids, session;
async function as(persona, { code = true } = {}) {
  await session.switchPersona(persona);
  if (!code) db.session.reauthenticatedAt = undefined;
}
beforeEach(async () => {
  db = mocks.createMockDatabase();
  session = new mocks.MockSessionRepository(db, mocks.mockBehavior);
  ids = new mocks.MockVerificationRepository(db, mocks.mockBehavior);
  await as('admin-femi');
});
const log = () => db.auditLog.filter((e) => e.action.startsWith('kyc.')).map((e) => `${e.action} ${e.target}`);
const press = () => {
  const keys = {};
  return { keyOf: (call) => (keys[call] ??= `key:${call}:${Math.random()}`), onNumberTakenBack() {} };
};
const openId = async (personId) => {
  const { number, photo } = db.ids[personId];
  return ids.openId(personId, { number: number?.id, photo: photo?.id });
};

test('each opening is written down, the name apart from the number, and looking at the lists is not', async () => {
  await ids.listQueue();
  await ids.listDecided();
  assert.deepEqual(log(), []);
  const opened = await openId('mp-5');
  assert.equal(opened.details.lastName, 'Ouma');
  assert.equal(opened.idCase.numberOnAnotherAccount, true);
  assert.deepEqual(log(), ['kyc.payload_access mp-5:government_id', 'kyc.payload_access mp-5:id_details', 'kyc.document_access mp-5/passport.jpg']);
  await openId('mp-5');
  assert.equal(log().length, 6);
});

test('a number without its photo is not approved, and without a photo there is no file', async () => {
  const { idCase, file } = await openId('mu-2');
  assert.deepEqual([idCase.photo, file], [null, null]);
  await assert.rejects(ids.approveIdHalf(idCase, 'number', 'k1'), { code: 'ERR_KYC_INCOMPLETE' });
  // Nor beside a photo that was refused.
  const refused = await openId('mu-8');
  await assert.rejects(ids.approveIdHalf(refused.idCase, 'number', 'k2'), { code: 'ERR_KYC_INCOMPLETE' });
  // It can be refused, and is let go then.
  await refuseIdHalf(ids, idCase, 'number', 'other', press());
  assert.equal(db.ids['mu-2'].onFile, undefined);
  assert.equal(await openId('mu-2'), null);
  assert.equal(db.users['mu-2'].verificationStatus, 'rejected');
});

test('two approvals make somebody verified, and each is decided once', async () => {
  const { idCase } = await openId('mu-5');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  assert.equal(db.users['mu-5'].verificationStatus, 'in_review');
  await ids.approveIdHalf(idCase, 'photo', 'k2');
  assert.equal(db.users['mu-5'].verificationStatus, 'verified');
  await assert.rejects(ids.rejectIdHalf(idCase, 'photo', 'other', 'k3'), { code: 'ERR_ALREADY_REVIEWED' });
  assert.ok(!idCaseRows(await ids.listQueue()).some((row) => row.personId === 'mu-5'));
});

test('an approval is named by its time, to the microsecond', async () => {
  const [number] = (await ids.listDecided()).filter((step) => step.stepId === 'ks-10');
  assert.match(number.reviewedAt, /\.\d{6}\+00:00$/);
  const cut = new Date(number.reviewedAt).toISOString();
  await assert.rejects(ids.takeBack('ks-10', cut, 'mismatch', 'k1'), { code: 'ERR_DECIDED_AGAIN' });
  await ids.takeBack('ks-10', number.reviewedAt, 'mismatch', 'k2');
  await ids.takeBack('ks-10', number.reviewedAt, 'mismatch', 'k2');
  await assert.rejects(ids.takeBack('ks-10', number.reviewedAt, 'mismatch', 'k3'), { code: 'ERR_DECIDED_AGAIN' });
  assert.equal(db.providers['mp-1'].verificationStatus, 'rejected');
  assert.equal(log().filter((line) => line.startsWith('kyc.reopen_step')).length, 1);
  // The photo keeps its own approval.
  assert.equal(db.ids['mp-1'].photo.status, 'verified');
});

test('only what a person can send again is taken back, and for a reason every app has words for', async () => {
  const decided = Object.fromEntries((await ids.listDecided()).map((step) => [step.stepId, step]));
  await assert.rejects(ids.takeBack('ks-10', decided['ks-10'].reviewedAt, 'failedLiveness', 'k1'), { code: 'ERR_INVALID_ARGUMENT' });
  db.verificationQueue['vq-7'].status = 'approved';
  await assert.rejects(ids.takeBack('vq-7', decided['vq-7'].reviewedAt, 'other', 'k2'), { code: 'ERR_KYC_STEP_INVALID' });
  await ids.takeBack('vq-6', decided['vq-6'].reviewedAt, 'docExpired', 'k3');
  assert.equal((await ids.listDecided())[0].stepId, 'vq-6', 'it stands on top now, as refused');
  assert.equal((await ids.listDecided())[0].decision, 'rejected');
});

test('an ID that has run out is refused whole, also when its number was approved a moment ago', async () => {
  const yaw = await openId('mp-3');
  await refuseIdHalf(ids, yaw.idCase, 'photo', 'docExpired', press());
  assert.deepEqual([db.ids['mp-3'].number.reasonKey, db.ids['mp-3'].photo.reasonKey], ['kycRejectDocExpired', 'kycRejectDocExpired']);
  const { idCase } = await openId('mu-5');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  const now = { ...idCase, number: { ...idCase.number, status: 'verified', reviewedAt: undefined } };
  await refuseIdHalf(ids, now, 'photo', 'docExpired', press());
  assert.deepEqual([db.ids['mu-5'].number.status, db.ids['mu-5'].photo.status], ['rejected', 'rejected']);
  const emeka = await openId('mp-1');
  await takeIdHalfBack(ids, emeka.idCase, 'photo', 'docExpired', press());
  assert.deepEqual([db.ids['mp-1'].number.status, db.ids['mp-1'].photo.status], ['rejected', 'rejected']);
});

test('who may open and decide: the roles of the server, in their own countries, with a fresh code', async () => {
  const { idCase } = await openId('mu-5');
  await as('admin-femi', { code: false });
  await assert.rejects(openId('mu-5'), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(ids.openIdFile('mu-5/id.jpg'), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(ids.takeBack('ks-10', 'x', 'other', 'k1'), { code: 'ERR_REAUTH_REQUIRED' });
  // A decision alone needs no fresh code.
  await ids.approveIdHalf(idCase, 'number', 'k2');
  for (const persona of ['admin-kojo', 'admin-zainab', 'admin-bisi']) {
    await as(persona);
    await assert.rejects(openId('mu-5'), { code: 'ERR_PERMISSION_DENIED' }, persona);
    await assert.rejects(ids.listDecided(), { code: 'ERR_PERMISSION_DENIED' }, persona);
    await assert.rejects(ids.takeBack('ks-10', 'x', 'other', 'k3'), { code: 'ERR_PERMISSION_DENIED' }, persona);
  }
  // Nigeria and Rwanda only.
  await as('admin-ngozi');
  await openId('mu-5');
  await assert.rejects(openId('mp-5'), { code: 'ERR_PERMISSION_DENIED' });
  await assert.rejects(ids.openIdFile('mp-5/passport.jpg'), { code: 'ERR_PERMISSION_DENIED' });
  assert.ok((await ids.listDecided()).every((step) => step.country === 'NG'));
  const ghana = db.ids['mp-3'].number;
  await assert.rejects(ids.takeBack(ghana.id, ghana.reviewedAt, 'other', 'k4'), { code: 'ERR_PERMISSION_DENIED' });
});

test('what was decided: the newest first, for 90 days, and a page begins after the last row', async () => {
  const all = await ids.listDecided();
  assert.deepEqual(all.map((step) => step.reviewedAt), all.map((step) => step.reviewedAt).sort().reverse());
  assert.ok(all.every((step) => step.reviewerName === 'Femi Adebayo'));
  const rest = await ids.listDecided(all[1].reviewedAt);
  assert.deepEqual(rest.map((step) => step.stepId), all.slice(2).map((step) => step.stepId));
  db.ids['mp-1'].number.reviewedAt = '2026-01-01T00:00:00.000001+00:00';
  assert.ok(!(await ids.listDecided()).some((step) => step.stepId === 'ks-10'));
  // What was sent again is back in the queue and not here.
  Object.assign(db.ids['mu-8'].photo, { status: 'in_review', reviewedAt: undefined });
  assert.ok(!(await ids.listDecided()).some((step) => step.stepId === 'ks-9'));
});
