// The verification queue on Supabase, with a stand-in for the server: what a second press does when
// the first one's answer was lost, or when another officer was quicker. Run: npm test -w apps/web-admin
// The stand-in answers as decide_kyc_step and decide_business_verification do: a key it knows gets
// its stored answer, and only a step is refused once it has been decided.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/console.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { dict } = await import('../src/lib/i18n.ts');
const { SupabaseVerificationRepository } = await import('../src/lib/supabase/verificationRepository.ts');
const { rowIsOutOfDate } = await import('../src/lib/supabase/verificationMappers.ts');

const SUBMITTED = '2026-12-20T09:00:00Z';
const step = (id) => ({
  step_id: id,
  user_id: `person-${id}`,
  kind: 'police_clearance',
  attempt_count: 1,
  upload_refs: [`${id}.jpg`],
  submitted_at: SUBMITTED,
  country_code: 'NG',
});
const business = (id) => ({
  organization_id: id,
  legal_name: 'SwiftErrands Ltd',
  country_code: 'NG',
  verification_status: 'pending',
  created_at: SUBMITTED,
});

function server({ steps = [], businesses = [] }) {
  const status = new Map([
    ...steps.map((s) => [s.step_id, 'in_review']),
    ...businesses.map((b) => [b.organization_id, 'pending']),
  ]);
  const answers = new Map();
  const calls = [];
  const state = { loseNextAnswer: false };
  const rpc = async (name, args) => {
    if (name === 'admin_business_profile') {
      return { organization_id: args.p_organization_id, verification_status: status.get(args.p_organization_id) };
    }
    calls.push([name, args]);
    const key = args.p_idempotency_key;
    if (!answers.has(key)) {
      const id = args.p_step_id ?? args.p_organization_id;
      if (args.p_step_id && status.get(id) !== 'in_review') throw new AppError('ERR_ILLEGAL_TRANSITION');
      const approved = args.p_decision === 'approved' || args.p_approve === true;
      status.set(id, approved ? 'verified' : 'rejected');
      answers.set(key, status.get(id));
    }
    if (state.loseNextAnswer) {
      state.loseNextAnswer = false;
      throw new AppError('ERR_NETWORK');
    }
    return answers.get(key);
  };
  const rpcRows = async (name) =>
    name === 'kyc_review_queue'
      ? steps.filter((s) => status.get(s.step_id) === 'in_review')
      : businesses.filter((b) => status.get(b.organization_id) === 'pending');
  /** One officer's console: each has its own memory of what it decided. */
  const officer = () => new SupabaseVerificationRepository({ rpc, rpcRows, selectList: async () => [] });
  return { calls, officer, state, status };
}

test('a second press with the same key gets the answer that was lost', async () => {
  const { calls, officer, state } = server({ steps: [step('s1'), step('s2')] });
  const console_ = officer();
  const [approved, rejected] = await console_.listQueue();
  state.loseNextAnswer = true;
  await assert.rejects(console_.approve('s1', 'key-1', approved), { code: 'ERR_NETWORK' });
  assert.equal((await console_.approve('s1', 'key-1', approved)).status, 'approved');
  state.loseNextAnswer = true;
  await assert.rejects(console_.reject('s2', 'mismatch', 'key-2', rejected), { code: 'ERR_NETWORK' });
  assert.equal((await console_.reject('s2', 'mismatch', 'key-2', rejected)).status, 'rejected');
  assert.deepEqual(calls.map(([, args]) => args.p_idempotency_key), ['key-1', 'key-1', 'key-2', 'key-2']);
  // What is decided has a list of its own, so it is gone from this one.
  assert.deepEqual(await console_.listQueue(), []);
});

test('a decided business stays in its list, because the list of decisions has steps only', async () => {
  const { officer } = server({ steps: [step('s1')], businesses: [business('b1')] });
  const console_ = officer();
  const queue = await console_.listQueue();
  await console_.approve('s1', 'key-1', queue[0]);
  await console_.approve('org:b1', 'key-2', queue[1]);
  assert.deepEqual((await console_.listQueue()).map((i) => [i.id, i.status]), [['org:b1', 'approved']]);
});

test('a step another officer has decided says so, and the page reads the queue again', async () => {
  const { officer, status } = server({ steps: [step('s1')] });
  const [first, second] = [officer(), officer()];
  const [seen] = await second.listQueue();
  await first.approve('s1', 'key-1', seen);
  await assert.rejects(second.reject('s1', 'mismatch', 'key-2', seen), { code: 'ERR_ALREADY_REVIEWED' });
  await assert.rejects(second.approve('s1', 'key-3', seen), { code: 'ERR_ALREADY_REVIEWED' });
  // Opening the old row says the same.
  await assert.rejects(second.getItem('s1'), { code: 'ERR_ALREADY_REVIEWED' });
  assert.equal(status.get('s1'), 'verified');
  assert.equal(rowIsOutOfDate('ERR_ALREADY_REVIEWED'), true);
  assert.equal(rowIsOutOfDate('ERR_SENT_AGAIN'), true);
  // The dialog stays open for a press that can simply be made again.
  assert.equal(rowIsOutOfDate('ERR_NETWORK'), false);
});

test("a late press never undoes another officer's decision on a business", async () => {
  const { calls, officer, status } = server({ businesses: [business('b1')] });
  const [first, second] = [officer(), officer()];
  const [seen] = await second.listQueue();
  await first.approve('org:b1', 'key-1', seen);
  await assert.rejects(second.reject('org:b1', 'other', 'key-2', seen), { code: 'ERR_ALREADY_REVIEWED' });
  await assert.rejects(second.approve('org:b1', 'key-3', seen), { code: 'ERR_ALREADY_REVIEWED' });
  assert.equal(status.get('b1'), 'verified');
  assert.equal(calls.length, 1);
});

test('a business decision whose answer was lost is confirmed, not sent twice', async () => {
  const { calls, officer, state } = server({ businesses: [business('b1')] });
  const console_ = officer();
  const [seen] = await console_.listQueue();
  state.loseNextAnswer = true;
  await assert.rejects(console_.reject('org:b1', 'docUnreadable', 'key-1', seen), { code: 'ERR_NETWORK' });
  assert.equal((await console_.reject('org:b1', 'docUnreadable', 'key-1', seen)).status, 'rejected');
  assert.equal(calls.length, 1);
});

test('a document whose file does not arrive asks to try again, and never says the record is gone', async () => {
  let arrives = false;
  const gateway = {
    rpcRows: async (name) => (name === 'kyc_review_queue' ? [step('s1')] : []),
    selectList: async () => [],
    auth: {
      mfa: {
        getAuthenticatorAssuranceLevel: async () => ({
          data: {
            currentLevel: 'aal2',
            currentAuthenticationMethods: [{ method: 'totp', timestamp: Math.floor(Date.now() / 1000) }],
          },
          error: null,
        }),
      },
    },
    invoke: async () => ({ url: 'https://files.example/one-minute' }),
    privateFileAt: async () => (arrives ? new Blob(['x'], { type: 'image/png' }) : null),
  };
  const console_ = new SupabaseVerificationRepository(gateway);
  await console_.listQueue();
  await assert.rejects(console_.requestDocumentView('s1', 'key-1'), { code: 'ERR_FILE_NOT_OPENED' });
  assert.match(dict.errors.ERR_FILE_NOT_OPENED, /Try again/);
  arrives = true;
  assert.equal((await console_.requestDocumentView('s1', 'key-1')).uploadRef, 's1.jpg');
});

test('a step missing from a full queue is not decided: it may have been sent again', async () => {
  const waiting = Array.from({ length: 200 }, (_, i) => step(`w${i}`));
  const { calls, officer } = server({ steps: waiting });
  const console_ = officer();
  const [any] = await console_.listQueue();
  await assert.rejects(console_.approve('s1', 'key-1', { ...any, id: 's1' }), { code: 'ERR_ILLEGAL_TRANSITION' });
  assert.equal(calls.length, 0);
  assert.equal(rowIsOutOfDate('ERR_ILLEGAL_TRANSITION'), true);
});
