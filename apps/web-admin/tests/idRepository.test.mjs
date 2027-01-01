// One person's ID on Supabase, with a stand-in for the server that answers as get_kyc_step_payload,
// decide_kyc_step, reopen_kyc_step and kyc_decided_steps do (supabase/migrations/20261230210300 and
// 20261230210400, pgTAP 187). Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/console.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { dict } = await import('../src/lib/i18n.ts');
const { afterDecision } = await import('../src/lib/idCase.ts');
const { refuseIdHalf, takeIdHalfBack } = await import('../src/lib/idDecisions.ts');
const { SupabaseVerificationRepository } = await import('../src/lib/supabase/verificationRepository.ts');

const PERSON = 'person-1';
const OFFICER = 'officer-1';

/** Times as PostgREST writes them: microseconds and an offset. Each is later than the one before. */
let tick = 0;
const serverTime = () => {
  tick += 1;
  return `2026-12-30T21:${String(10 + Math.floor(tick / 60)).padStart(2, '0')}:${String(tick % 60).padStart(2, '0')}.${String(100_001 + tick * 37).padStart(6, '0')}+00:00`;
};

const half = (stepId, kind, status, more = {}) => ({
  step_id: stepId, kind, status, reason_key: null, submitted_at: '2026-12-28T09:00:00.000007+00:00',
  reviewed_at: ['verified', 'rejected'].includes(status) ? serverTime() : null, reviewer_id: null,
  upload_refs: [], ...more,
});

function server({ number, photo, onFile = true, codeAgeMs = 0 } = {}) {
  const steps = [
    ...(number ? [half('n1', 'government_id', number)] : []),
    ...(photo ? [half('p1', 'id_document_capture', photo, { upload_refs: [`${PERSON}/front.jpg`] })] : []),
  ];
  const state = { onFile, lose: [], calls: [], arrives: true, others: [] };
  const find = (id) => steps.find((s) => s.step_id === id);
  const answers = new Map();

  const settle = (step, status, reason) => {
    Object.assign(step, { status, reason_key: reason ?? null, reviewed_at: serverTime(), reviewer_id: OFFICER });
    if (step.kind === 'government_id' && status === 'rejected') state.onFile = false;
  };
  const keyed = (name, args, run) => {
    const { p_idempotency_key: key, ...rest } = args;
    const known = answers.get(key);
    if (known) {
      if (known.name !== name || known.rest !== JSON.stringify(rest)) throw new AppError('ERR_IDEMPOTENCY_KEY_REUSED');
      return known.answer;
    }
    const answer = run();
    answers.set(key, { name, rest: JSON.stringify(rest), answer });
    return answer;
  };
  const functions = {
    get_kyc_step_payload({ p_step_id }) {
      const step = find(p_step_id);
      if (!state.onFile && step.kind === 'government_id') return null;
      const part = (kind) => {
        const row = steps.find((s) => s.kind === kind);
        if (!row) return null;
        const { kind: _kind, reviewer_id: _by, upload_refs, ...rest } = row;
        return kind === 'id_document_capture' ? { ...rest, upload_refs } : rest;
      };
      const typed = state.onFile ? { id_type: 'passport', id_number: 'B1870008', issuing_country: 'NG', issuing_country_given: true } : { id_type: null, id_number: null, issuing_country: null, issuing_country_given: null };
      return { ...typed, number_on_another_account: false, first_name: null, last_name: null, date_of_birth: null, number: part('government_id'), photo: part('id_document_capture') };
    },
    decide_kyc_step: (args) =>
      keyed('decide_kyc_step', args, () => {
        const step = find(args.p_step_id);
        if (step.status !== 'in_review') throw new AppError('ERR_ILLEGAL_TRANSITION');
        if (args.p_decision === 'approved' && step.kind === 'government_id' && !['in_review', 'verified'].includes(steps.find((s) => s.kind === 'id_document_capture')?.status)) throw new AppError('ERR_KYC_INCOMPLETE');
        settle(step, args.p_decision === 'approved' ? 'verified' : 'rejected', args.p_reason_key);
        return step.status;
      }),
    reopen_kyc_step: (args) => {
      if (typeof args.p_reviewed_at !== 'string') throw new AppError('ERR_INVALID_ARGUMENT', { details: 'reviewed_at' });
      return keyed('reopen_kyc_step', args, () => {
        const step = find(args.p_step_id);
        if (step.status !== 'verified' || step.reviewed_at !== args.p_reviewed_at) throw new AppError('ERR_ILLEGAL_TRANSITION');
        settle(step, 'rejected', args.p_reason_key);
        return 'rejected';
      });
    },
  };
  const gateway = {
    async rpc(name, args) {
      state.calls.push([name, args]);
      const nth = state.calls.filter(([called]) => called === name).length;
      const at = state.lose.findIndex((lost) => lost.name === name && (lost.call ?? nth) === nth);
      const fate = at < 0 ? undefined : state.lose.splice(at, 1)[0].how;
      if (fate === 'never arrives') throw new AppError('ERR_NETWORK');
      const answer = functions[name](args);
      if (fate === 'answer is lost') throw new AppError('ERR_NETWORK');
      return structuredClone(answer);
    },
    async rpcRows(name, args) {
      state.calls.push([name, args]);
      if (name === 'kyc_review_queue') {
        const files = steps.find((s) => s.kind === 'id_document_capture')?.upload_refs ?? [];
        return [
          ...state.others,
          ...steps.filter((s) => s.status === 'in_review').map((s) => ({ step_id: s.step_id, user_id: PERSON, kind: s.kind, attempt_count: 1, upload_refs: files, submitted_at: s.submitted_at, country_code: 'NG' })),
        ];
      }
      assert.equal(name, 'kyc_decided_steps');
      return steps
        .filter((s) => ['verified', 'rejected'].includes(s.status))
        .filter((s) => args.p_before === undefined || s.reviewed_at < args.p_before)
        .sort((a, b) => b.reviewed_at.localeCompare(a.reviewed_at))
        .map((s) => ({ step_id: s.step_id, user_id: PERSON, person_name: 'Ada N.', kind: s.kind, decision: s.status === 'verified' ? 'approved' : 'rejected', reason_key: s.reason_key, reviewer_id: s.reviewer_id, reviewer_name: 'Officer One', reviewed_at: s.reviewed_at, submitted_at: s.submitted_at, attempt_count: 1, country_code: 'NG' }));
    },
    async invoke(name, body) {
      state.calls.push([name, body]);
      return { url: 'https://files.example/one-minute' };
    },
    privateFileAt: async () => (state.arrives ? new Blob(['a picture'], { type: 'image/jpeg' }) : null),
    auth: {
      getSession: async () => ({ data: { session: { user: { id: OFFICER } } } }),
      mfa: {
        getAuthenticatorAssuranceLevel: async () => ({
          data: { currentLevel: 'aal2', currentAuthenticationMethods: [{ method: 'totp', timestamp: (Date.now() - codeAgeMs) / 1000 }] },
          error: null,
        }),
      },
    },
  };
  const repository = new SupabaseVerificationRepository(gateway);
  const names = () => state.calls.map(([name]) => name);
  const sent = (name) => state.calls.filter(([called]) => called === name).map(([, args]) => args);
  /** What the page does: one key for each call, and the same one when the button is pressed again. */
  const keys = {};
  const press = (onNumberTakenBack = () => {}) => ({
    keyOf: (call) => (keys[call] ??= `key-${Object.keys(keys).length + 1}-${call}`),
    onNumberTakenBack,
  });
  const open = async () => (await repository.openId(PERSON, { number: number && 'n1', photo: photo && 'p1' })).idCase;
  const standing = () => steps.map((s) => `${s.step_id} ${s.status} ${s.reason_key ?? ''}`.trim());
  return { find, names, open, press, repository, sent, standing, state, steps };
}

test('an opening asks once for what was typed and once for the photo, and says why', async () => {
  const { names, repository, sent } = server({ number: 'verified', photo: 'in_review' });
  const opened = await repository.openId(PERSON, { number: 'n1', photo: 'p1' });
  assert.deepEqual(names(), ['get_kyc_step_payload', 'kyc-document-url']);
  // The photo's step: the number's answers nothing once its number is off file.
  assert.deepEqual(sent('get_kyc_step_payload'), [{ p_step_id: 'p1', p_reason_code: 'kyc_review' }]);
  assert.deepEqual(sent('kyc-document-url'), [{ upload_ref: `${PERSON}/front.jpg`, reason_code: 'kyc_review' }]);
  assert.equal(opened.details.idNumber, 'B1870008');
  assert.equal(opened.file.uploadRef, `${PERSON}/front.jpg`);
  assert.equal(await opened.file.blob.text(), 'a picture');
  // No address anybody could pass on.
  assert.equal(JSON.stringify(opened).includes('files.example'), false);
  // From the list of decisions nothing has to wait for one, and the log says so.
  await repository.openId(PERSON, { photo: 'p1' }, { recheck: true });
  assert.deepEqual([sent('get_kyc_step_payload')[1].p_reason_code, sent('kyc-document-url')[1].reason_code], ['kyc_recheck', 'kyc_recheck']);
});

test('without a fresh code nothing is asked for at all', async () => {
  const { names, repository } = server({ number: 'in_review', photo: 'in_review', codeAgeMs: 301_000 });
  await assert.rejects(repository.openId(PERSON, { photo: 'p1' }), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(repository.openIdFile(`${PERSON}/front.jpg`), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(repository.takeBack('n1', 'x', 'other', 'key'), { code: 'ERR_REAUTH_REQUIRED' });
  assert.deepEqual(names(), []);
});

test('a number without a photo is read from its own step, and no file is asked for', async () => {
  const { names, repository, sent } = server({ number: 'in_review' });
  const opened = await repository.openId(PERSON, { number: 'n1' });
  assert.equal(sent('get_kyc_step_payload')[0].p_step_id, 'n1');
  assert.equal(opened.idCase.photo, null);
  assert.equal(opened.file, null);
  assert.deepEqual(names(), ['get_kyc_step_payload']);
});

test('a number that was let go has nothing to show from its own step', async () => {
  const { repository } = server({ number: 'rejected', onFile: false });
  assert.equal(await repository.openId(PERSON, { number: 'n1' }), null);
});

test('a photo that does not arrive is asked for again by itself, and what was typed is there', async () => {
  const { names, repository, state } = server({ number: 'in_review', photo: 'in_review' });
  state.arrives = false;
  const opened = await repository.openId(PERSON, { photo: 'p1' });
  assert.equal(opened.details.idNumber, 'B1870008');
  assert.equal(opened.file, null);
  assert.equal(opened.fileError.code, 'ERR_FILE_NOT_OPENED');
  assert.ok(dict.errors.ERR_FILE_NOT_OPENED);
  state.arrives = true;
  assert.equal((await repository.openIdFile(`${PERSON}/front.jpg`)).uploadRef, `${PERSON}/front.jpg`);
  assert.deepEqual(names(), ['get_kyc_step_payload', 'kyc-document-url', 'kyc-document-url']);
});

test('the approval that is taken back is named by the very text the server wrote', async () => {
  const { find, repository, sent, standing } = server({ number: 'verified', photo: 'verified' });
  const [photo, number] = await repository.listDecided();
  assert.deepEqual([photo.stepId, number.stepId], ['p1', 'n1']);
  assert.match(number.reviewedAt, /T\d\d:\d\d:\d\d\.\d{6}\+00:00$/, 'six digits after the point');
  assert.equal(number.reviewedAt, find('n1').reviewed_at);

  // What a Date makes of it is no approval the server knows.
  const cut = new Date(number.reviewedAt).toISOString();
  await assert.rejects(repository.takeBack('n1', cut, 'mismatch', 'key-cut'), { code: 'ERR_DECIDED_AGAIN' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 verified']);

  await repository.takeBack('n1', number.reviewedAt, 'mismatch', 'key-1');
  assert.deepEqual(sent('reopen_kyc_step').at(-1), {
    p_idempotency_key: 'key-1', p_step_id: 'n1', p_reason_key: 'kycRejectMismatch', p_reviewed_at: number.reviewedAt,
  });
  assert.deepEqual(standing(), ['n1 rejected kycRejectMismatch', 'p1 verified']);
  // The same from the page of the ID.
  const { idCase } = await repository.openId(PERSON, { photo: 'p1' });
  assert.equal(idCase.photo.reviewedAt, find('p1').reviewed_at);
});

test('the next page of what was decided begins at the text of the last row', async () => {
  const { repository, sent } = server({ number: 'verified', photo: 'verified' });
  const [newest] = await repository.listDecided();
  const older = await repository.listDecided(newest.reviewedAt);
  assert.deepEqual(older.map((step) => step.stepId), ['n1']);
  assert.deepEqual(sent('kyc_decided_steps'), [
    { p_limit: 100, p_before: undefined },
    { p_limit: 100, p_before: newest.reviewedAt },
  ]);
});

test('an approval somebody decided again meanwhile is left alone, and the officer is told', async () => {
  const { find, open, press, repository, standing } = server({ number: 'verified', photo: 'verified' });
  const seen = await open();
  Object.assign(find('n1'), { reviewed_at: serverTime(), reviewer_id: 'officer-2' });
  await assert.rejects(takeIdHalfBack(repository, seen, 'number', 'mismatch', press()), { code: 'ERR_DECIDED_AGAIN' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 verified']);
  assert.match(dict.errors.ERR_DECIDED_AGAIN, /decided again in the meantime, so nothing was taken back/);
});

test('nothing is decided on an ID of which something else waits by now', async () => {
  for (const change of [
    ({ find }) => { find('n1').submitted_at = '2026-12-31T09:00:00+00:00'; },
    ({ find }) => { Object.assign(find('p1'), { submitted_at: '2026-12-31T09:00:00+00:00', upload_refs: [`${PERSON}/new.jpg`] }); },
  ]) {
    for (const which of ['number', 'photo']) {
      const all = server({ number: 'in_review', photo: 'in_review' });
      const seen = await all.open();
      change(all);
      await assert.rejects(all.repository.approveIdHalf(seen, which, 'key-1'), { code: 'ERR_SENT_AGAIN' });
      await assert.rejects(all.repository.rejectIdHalf(seen, which, 'mismatch', 'key-2'), { code: 'ERR_SENT_AGAIN' });
      assert.deepEqual(all.standing(), ['n1 in_review', 'p1 in_review']);
      assert.ok(!all.names().includes('decide_kyc_step'));
    }
  }
});

test('a second press gets the answer that was lost, and somebody else\'s decision stands', async () => {
  const { find, open, repository, sent, standing, state } = server({ number: 'in_review', photo: 'in_review' });
  const seen = await open();
  state.lose.push({ name: 'decide_kyc_step', how: 'answer is lost' });
  await assert.rejects(repository.approveIdHalf(seen, 'number', 'key-1'), { code: 'ERR_NETWORK' });
  await repository.approveIdHalf(seen, 'number', 'key-1');
  assert.deepEqual(sent('decide_kyc_step').map((args) => args.p_idempotency_key), ['key-1', 'key-1']);
  Object.assign(find('p1'), { status: 'verified', reviewed_at: serverTime() });
  await assert.rejects(repository.rejectIdHalf(seen, 'photo', 'other', 'key-2'), { code: 'ERR_ALREADY_REVIEWED' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 verified']);
});

test('a step that is missing from a full queue is not decided: it may have been sent again', async () => {
  const { find, names, open, repository, state } = server({ number: 'in_review', photo: 'in_review' });
  const seen = await open();
  find('n1').status = 'verified';
  state.others = Array.from({ length: 200 }, (_, i) => ({ step_id: `w${i}`, user_id: `other-${i}`, kind: 'government_id', upload_refs: [], submitted_at: '2026-12-01T09:00:00+00:00' }));
  await assert.rejects(repository.approveIdHalf(seen, 'number', 'key-1'), { code: 'ERR_ILLEGAL_TRANSITION' });
  assert.ok(!names().includes('decide_kyc_step'));
});

test('the server is the last to say that a number has no photo', async () => {
  const { find, open, repository } = server({ number: 'in_review', photo: 'in_review' });
  const seen = await open();
  // Refused by a colleague a moment ago: the queue has lost the row, and nothing new has come.
  Object.assign(find('p1'), { status: 'rejected', reviewed_at: serverTime() });
  await assert.rejects(repository.approveIdHalf(seen, 'number', 'key-1'), { code: 'ERR_KYC_INCOMPLETE' });
  assert.match(dict.errors.ERR_KYC_INCOMPLETE, /photo of this ID is missing or was refused/);
});

// ---------------------------------------------------------------------------
// An ID that has run out, whose number is approved. The person could not send the next one, so the
// number's approval goes with the photo (src/lib/idDecisions.ts).
// ---------------------------------------------------------------------------

const BOTH_REFUSED = ['n1 rejected kycRejectDocExpired', 'p1 rejected kycRejectDocExpired'];

test('a photo that has run out: the number first, then the photo', async () => {
  const { names, open, press, repository, sent, standing } = server({ number: 'verified', photo: 'in_review' });
  const seen = await open();
  const before = names().length;
  await refuseIdHalf(repository, seen, 'photo', 'docExpired', press());
  assert.deepEqual(standing(), BOTH_REFUSED);
  // Looked at again before the first thing is written.
  assert.deepEqual(names().slice(before), ['kyc_review_queue', 'reopen_kyc_step', 'kyc_review_queue', 'decide_kyc_step']);
  assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, seen.number.reviewedAt);
  assert.notEqual(sent('reopen_kyc_step')[0].p_idempotency_key, sent('decide_kyc_step')[0].p_idempotency_key);
});

test('any other reason leaves the number approved', async () => {
  for (const reason of ['docUnreadable', 'mismatch', 'other']) {
    const { open, press, repository, sent, standing } = server({ number: 'verified', photo: 'in_review' });
    await refuseIdHalf(repository, await open(), 'photo', reason, press());
    assert.deepEqual(sent('reopen_kyc_step'), [], reason);
    assert.equal(standing()[0], 'n1 verified');
  }
});

test('whichever of the two calls is lost, the next press brings both to an end', async () => {
  for (const name of ['reopen_kyc_step', 'decide_kyc_step']) {
    for (const how of ['never arrives', 'answer is lost']) {
      const { open, press, repository, sent, standing, state } = server({ number: 'verified', photo: 'in_review' });
      let seen = await open();
      const again = press(() => { seen = afterDecision(seen, 'number', { refusedFor: 'docExpired' }); });
      state.lose.push({ name, how });
      await assert.rejects(refuseIdHalf(repository, seen, 'photo', 'docExpired', again), { code: 'ERR_NETWORK' });
      // In between the person has the whole form, or nothing has changed. Never a photo alone, which
      // would leave them unable to send an ID with another number.
      assert.ok(!(standing()[0] === 'n1 verified' && standing()[1].startsWith('p1 rejected')), `${name} ${how}`);
      // What did happen is on the page, whatever came of the second call.
      assert.equal(seen.number.status, name === 'decide_kyc_step' ? 'rejected' : 'verified', `${name} ${how}`);
      await refuseIdHalf(repository, seen, 'photo', 'docExpired', again);
      assert.deepEqual(standing(), BOTH_REFUSED, `${name} ${how}`);
      const keys = sent(name).map((args) => args.p_idempotency_key);
      assert.equal(new Set(keys).size, 1, 'the same key each time');
    }
  }
});

test('a number approved in this very opening goes along too', async () => {
  const { find, open, press, repository, sent, standing, state } = server({ number: 'in_review', photo: 'in_review' });
  let seen = await open();
  await repository.approveIdHalf(seen, 'number', 'key-approve');
  seen = afterDecision(seen, 'number', 'approved');
  const approvedAt = find('n1').reviewed_at;
  assert.equal(seen.number.reviewedAt, undefined, 'nobody told the page when');
  const again = press(() => { seen = afterDecision(seen, 'number', { refusedFor: 'docExpired' }); });
  state.lose.push({ name: 'decide_kyc_step', how: 'never arrives' });
  await assert.rejects(refuseIdHalf(repository, seen, 'photo', 'docExpired', again), { code: 'ERR_NETWORK' });
  assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, approvedAt, 'read from the list of decisions');
  await refuseIdHalf(repository, seen, 'photo', 'docExpired', again);
  assert.deepEqual(standing(), BOTH_REFUSED);
  assert.equal(sent('reopen_kyc_step').length, 1);
});

test('the same when the answer to the first call is lost and the page knows nothing of it', async () => {
  const { open, press, repository, standing, state } = server({ number: 'in_review', photo: 'in_review' });
  await repository.approveIdHalf(await open(), 'number', 'key-approve');
  const seen = afterDecision(await open(), 'number', 'approved');
  state.lose.push({ name: 'reopen_kyc_step', how: 'answer is lost' });
  const again = press();
  await assert.rejects(refuseIdHalf(repository, seen, 'photo', 'docExpired', again), { code: 'ERR_NETWORK' });
  await refuseIdHalf(repository, seen, 'photo', 'docExpired', again);
  assert.deepEqual(standing(), BOTH_REFUSED);
});

test('an approval given a moment ago is taken back by its own time', async () => {
  const { find, open, press, repository, sent, standing } = server({ number: 'in_review', photo: 'in_review' });
  let seen = await open();
  await repository.approveIdHalf(seen, 'photo', 'key-approve');
  seen = afterDecision(seen, 'photo', 'approved');
  const approvedAt = find('p1').reviewed_at;
  await takeIdHalfBack(repository, seen, 'photo', 'docUnreadable', press());
  assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, approvedAt);
  assert.deepEqual(standing(), ['n1 in_review', 'p1 rejected kycRejectDocUnreadable']);
  // Pressed once more, with a new key: there is no approval left.
  await assert.rejects(takeIdHalfBack(repository, seen, 'photo', 'docUnreadable', { ...press(), keyOf: () => 'another' }), { code: 'ERR_DECIDED_AGAIN' });
});

test("nobody takes back an approval they did not see: a colleague's stays", async () => {
  const { find, open, press, repository, standing } = server({ number: 'in_review', photo: 'in_review' });
  const seen = afterDecision(await open(), 'number', 'approved');
  Object.assign(find('n1'), { status: 'verified', reviewed_at: serverTime(), reviewer_id: 'officer-2' });
  await assert.rejects(refuseIdHalf(repository, seen, 'photo', 'docExpired', press()), { code: 'ERR_DECIDED_AGAIN' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 in_review']);
});

test('no approval is lost over a photo that was replaced meanwhile', async () => {
  const { find, open, press, repository, sent, standing } = server({ number: 'verified', photo: 'in_review' });
  const seen = await open();
  Object.assign(find('p1'), { submitted_at: '2026-12-31T09:00:00+00:00', upload_refs: [`${PERSON}/new.jpg`] });
  await assert.rejects(refuseIdHalf(repository, seen, 'photo', 'docExpired', press()), { code: 'ERR_SENT_AGAIN' });
  assert.deepEqual(sent('reopen_kyc_step'), []);
  assert.deepEqual(standing(), ['n1 verified', 'p1 in_review']);
});

test('taking back the photo of an ID that has run out takes the number along as well', async () => {
  for (const how of [undefined, 'never arrives', 'answer is lost']) {
    const { open, press, repository, sent, standing, state } = server({ number: 'verified', photo: 'verified' });
    let seen = await open();
    const again = press(() => { seen = afterDecision(seen, 'number', { refusedFor: 'docExpired' }); });
    if (how) {
      state.lose.push({ name: 'reopen_kyc_step', call: 2, how });
      await assert.rejects(takeIdHalfBack(repository, seen, 'photo', 'docExpired', again), { code: 'ERR_NETWORK' });
      assert.match(standing()[0], /^n1 rejected/, 'the number went first');
    }
    await takeIdHalfBack(repository, seen, 'photo', 'docExpired', again);
    assert.deepEqual(standing(), BOTH_REFUSED);
    assert.deepEqual([...new Set(sent('reopen_kyc_step').map((args) => args.p_step_id))], ['n1', 'p1']);
  }
  // For another reason the two stay two.
  const { open, press, repository, standing } = server({ number: 'verified', photo: 'verified' });
  await takeIdHalfBack(repository, await open(), 'photo', 'docUnreadable', press());
  assert.deepEqual(standing(), ['n1 verified', 'p1 rejected kycRejectDocUnreadable']);
});
