// The demo's stand-in for the server refuses what the server refuses, so that the demo and the browser
// tests show what an officer really meets. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/console.mjs';

const mocks = await import('../src/mocks/repositories.ts');
const { refuseId } = await import('../src/lib/idDecisions.ts');
const { afterDecision, idCaseRows } = await import('../src/lib/idCase.ts');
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
  return { keyOf: (call) => (keys[call] ??= `key:${call}:${Math.random()}`), onStep() {} };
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
  await refuseId(ids, idCase, 'number', 'other', press());
  assert.equal(db.ids['mu-2'].onFile, undefined);
  assert.equal(await openId('mu-2'), null);
  assert.equal(db.users['mu-2'].verificationStatus, 'rejected');
});

test('two approvals make somebody verified, and each is decided once', async () => {
  const { idCase } = await openId('mu-5');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  assert.equal(db.users['mu-5'].verificationStatus, 'in_review');
  const now = afterDecision(idCase, 'number', 'approved');
  await ids.approveIdHalf(now, 'photo', 'k2');
  assert.equal(db.users['mu-5'].verificationStatus, 'verified');
  await assert.rejects(ids.rejectIdHalf(now, 'photo', 'other', 'k3'), { code: 'ERR_ALREADY_REVIEWED' });
  assert.ok(!idCaseRows(await ids.listQueue()).some((row) => row.personId === 'mu-5'));
});

test('a page on which the other half still waits decides nothing once that is decided', async () => {
  const { idCase } = await openId('mu-5');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  await assert.rejects(ids.approveIdHalf(idCase, 'photo', 'k2'), { code: 'ERR_ILLEGAL_TRANSITION' });
  await assert.rejects(refuseId(ids, idCase, 'photo', 'mismatch', press()), { code: 'ERR_ILLEGAL_TRANSITION' });
  // This one would refuse the number first, which is decided already.
  await assert.rejects(refuseId(ids, idCase, 'photo', 'docExpired', press()), { code: 'ERR_ALREADY_REVIEWED' });
  assert.deepEqual([db.ids['mu-5'].number.status, db.ids['mu-5'].photo.status], ['verified', 'in_review']);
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

const reasons = (personId) => [db.ids[personId].number.reasonKey, db.ids[personId].photo.reasonKey];

test('an ID that has run out is refused whole, also when its number was approved a moment ago', async () => {
  const expired = ['kycRejectDocExpired', 'kycRejectDocExpired'];
  // The number is approved and the photo waits.
  await refuseId(ids, (await openId('mp-3')).idCase, 'photo', 'docExpired', press());
  assert.deepEqual(reasons('mp-3'), expired);
  // Approved a moment ago, so the page does not know when.
  const { idCase } = await openId('mu-5');
  await ids.approveIdHalf(idCase, 'number', 'k1');
  await refuseId(ids, afterDecision(idCase, 'number', 'approved'), 'photo', 'docExpired', press());
  assert.deepEqual(reasons('mu-5'), expired);
  // Both are approved.
  await refuseId(ids, (await openId('mp-1')).idCase, 'number', 'docExpired', press());
  assert.deepEqual(reasons('mp-1'), expired);
  // Both wait, and the number is the one the press was about.
  await refuseId(ids, (await openId('mp-5')).idCase, 'number', 'docUnreadable', press());
  assert.deepEqual(reasons('mp-5'), ['kycRejectDocUnreadable', 'kycRejectDocUnreadable']);
});

test('the number of a suspended provider stays, for everybody but a super admin', async () => {
  const blessing = () => openId('mp-4').then(({ idCase }) => idCase);
  const standing = () => [db.ids['mp-4'].number.status, db.ids['mp-4'].photo.status];
  for (const persona of ['admin-femi', 'admin-ngozi']) {
    await as(persona);
    const idCase = await blessing();
    assert.deepEqual(idCase.suspendedUntil, db.providers['mp-4'].suspension.until, persona);
    for (const [half, reason] of [['number', 'mismatch'], ['photo', 'docExpired']]) {
      await assert.rejects(refuseId(ids, idCase, half, reason, press()), { code: 'ERR_NUMBER_KEPT' }, persona);
    }
    assert.deepEqual(standing(), ['verified', 'verified'], persona);
  }
  // Somebody suspended after the page was opened: the page has to ask first, whoever presses.
  await as('admin-amina');
  const emeka = await openId('mp-1');
  const until = new Date(Date.now() + 86_400_000);
  db.providers['mp-1'].suspension = { reason: 'other', byAdminId: 'admin-amina', at: new Date(), until };
  await assert.rejects(refuseId(ids, emeka.idCase, 'number', 'other', press()), { code: 'ERR_NUMBER_KEPT', details: until });
  assert.equal(db.ids['mp-1'].number.status, 'verified');

  // The photo goes at any time, and a super admin takes the number back.
  await as('admin-femi');
  await refuseId(ids, await blessing(), 'photo', 'docUnreadable', press());
  assert.deepEqual(standing(), ['verified', 'rejected']);
  await as('admin-amina');
  await refuseId(ids, await blessing(), 'number', 'mismatch', press());
  assert.deepEqual(standing(), ['rejected', 'rejected']);
  assert.ok(db.providers['mp-4'].suspension.until > new Date(), 'the suspension goes on');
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

test('an approval of somebody suspended stays in the list, and for 90 days after that is over', async () => {
  const listed = async () => (await ids.listDecided()).filter((step) => step.personId === 'mp-4');
  const { suspension } = db.providers['mp-4'];
  // Approved 200 days ago. They stand at the end, and only the number says why it has to wait.
  const all = await ids.listDecided();
  assert.deepEqual(all.slice(-2).map((step) => [step.stepId, step.suspendedUntil]), [['ks-13', undefined], ['ks-12', suspension.until]]);
  const daysAgo = (days) => new Date(Date.now() - days * 86_400_000);
  suspension.until = daysAgo(89);
  assert.deepEqual((await listed()).map((step) => step.suspendedUntil), [undefined, undefined]);
  suspension.until = daysAgo(91);
  assert.deepEqual(await listed(), []);
  // Lifted early, which the directory writes down.
  suspension.until = daysAgo(-27);
  await as('admin-amina');
  await new mocks.MockDirectoryRepository(db, mocks.mockBehavior).unsuspendEntity('provider', 'mp-4', 'k1');
  await as('admin-femi');
  assert.equal((await listed()).length, 2);
  db.auditLog.find((entry) => entry.action === 'directory.unsuspend').at = daysAgo(91);
  assert.deepEqual(await listed(), []);
  // A refusal leaves after 90 days, also of somebody suspended: nobody has to take anything back.
  suspension.until = daysAgo(-27);
  db.providers['mp-4'].suspension = suspension;
  db.ids['mp-4'].number.status = 'rejected';
  assert.deepEqual((await listed()).map((step) => step.stepId), ['ks-13']);
});
