// One person's ID on Supabase, with a stand-in for the server that answers as get_kyc_step_payload,
// decide_kyc_step, reopen_kyc_step and kyc_decided_steps do (supabase/migrations/20261230210300,
// 20261230210400 and 20261231210100, pgTAP 187). Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/console.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { dict } = await import('../src/lib/i18n.ts');
const { afterDecision } = await import('../src/lib/idCase.ts');
const { refuseId } = await import('../src/lib/idDecisions.ts');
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
  const state = { onFile, lose: [], calls: [], reads: [], arrives: true, others: [], suspendedUntil: null, superAdmin: false };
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
        if (step.kind === 'government_id' && !state.superAdmin && Date.parse(state.suspendedUntil) > Date.now()) throw new AppError('ERR_ILLEGAL_TRANSITION', { details: 'suspended' });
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
    async selectList(table, columns, { inColumn, inValues }) {
      assert.deepEqual([table, columns, inColumn], ['provider_profiles', 'user_id, suspended_until', 'user_id']);
      if (inValues.length === 0) return [];
      state.reads.push([inValues, state.calls.length]);
      return inValues.map((id) => ({ user_id: id, suspended_until: state.suspendedUntil }));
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
  /** What the page does with an ID (useIdDesk.tsx): one key for each call, the same one when the button
   * is pressed again, and whatever is done by then on the screen. */
  const keys = {};
  const keyOf = (call) => (keys[call] ??= `key-${Object.keys(keys).length + 1}-${call}`);
  const open = async () => {
    const page = {
      seen: (await repository.openId(PERSON, { number: number && 'n1', photo: photo && 'p1' })).idCase,
      refuse: (which, reason) => refuseId(repository, page.seen, which, reason, { keyOf, onStep: (next) => { page.seen = next; } }),
      approve: async (which) => {
        await repository.approveIdHalf(page.seen, which, keyOf(`approve:${which}`));
        page.seen = afterDecision(page.seen, which, 'approved');
      },
    };
    return page;
  };
  const standing = () => steps.map((s) => `${s.step_id} ${s.status} ${s.reason_key ?? ''}`.trim());
  return { find, names, open, repository, sent, standing, state, steps };
}

test('an opening asks once for what was typed and once for the photo, and says why', async () => {
  const { names, repository, sent, state } = server({ number: 'verified', photo: 'in_review' });
  const opened = await repository.openId(PERSON, { number: 'n1', photo: 'p1' });
  assert.deepEqual(names(), ['get_kyc_step_payload', 'kyc-document-url']);
  // Whether they are suspended is asked before anything is handed out and written down.
  assert.deepEqual(state.reads, [[[PERSON], 0]]);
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
  const { names, repository, state } = server({ number: 'in_review', photo: 'in_review', codeAgeMs: 301_000 });
  await assert.rejects(repository.openId(PERSON, { photo: 'p1' }), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(repository.openIdFile(`${PERSON}/front.jpg`), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(repository.beforeTakingBack(PERSON), { code: 'ERR_REAUTH_REQUIRED' });
  await assert.rejects(repository.takeBack('n1', 'x', 'other', 'key'), { code: 'ERR_REAUTH_REQUIRED' });
  assert.deepEqual([names(), state.reads], [[], []]);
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
  const { find, open, standing } = server({ number: 'verified', photo: 'verified' });
  const page = await open();
  Object.assign(find('n1'), { reviewed_at: serverTime(), reviewer_id: 'officer-2' });
  await assert.rejects(page.refuse('number', 'mismatch'), { code: 'ERR_DECIDED_AGAIN' });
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
      const { seen } = await all.open();
      change(all);
      await assert.rejects(all.repository.approveIdHalf(seen, which, 'key-1'), { code: 'ERR_SENT_AGAIN' });
      await assert.rejects(all.repository.rejectIdHalf(seen, which, 'mismatch', 'key-2'), { code: 'ERR_SENT_AGAIN' });
      assert.deepEqual(all.standing(), ['n1 in_review', 'p1 in_review']);
      assert.ok(!all.names().includes('decide_kyc_step'));
    }
  }
});

test('a second press gets the answer that was lost, and somebody else\'s decision stands', async () => {
  const { find, open, sent, standing, state } = server({ number: 'in_review', photo: 'in_review' });
  const page = await open();
  state.lose.push({ name: 'decide_kyc_step', how: 'answer is lost' });
  await assert.rejects(page.approve('number'), { code: 'ERR_NETWORK' });
  await page.approve('number');
  const [first, second] = sent('decide_kyc_step').map((args) => args.p_idempotency_key);
  assert.equal(first, second);
  Object.assign(find('p1'), { status: 'verified', reviewed_at: serverTime() });
  await assert.rejects(page.refuse('photo', 'other'), { code: 'ERR_ALREADY_REVIEWED' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 verified']);
});

test('a step that is missing from a full queue is not decided: it may have been sent again', async () => {
  const { find, names, open, repository, state } = server({ number: 'in_review', photo: 'in_review' });
  const { seen } = await open();
  find('n1').status = 'verified';
  state.others = Array.from({ length: 200 }, (_, i) => ({ step_id: `w${i}`, user_id: `other-${i}`, kind: 'government_id', upload_refs: [], submitted_at: '2026-12-01T09:00:00+00:00' }));
  await assert.rejects(repository.approveIdHalf(seen, 'number', 'key-1'), { code: 'ERR_ILLEGAL_TRANSITION' });
  assert.ok(!names().includes('decide_kyc_step'));
});

test('the server is the last to say that a number has no photo', async () => {
  const { find, open } = server({ number: 'in_review', photo: 'verified' });
  const page = await open();
  // A colleague took the approval back a moment ago. It did not wait on the screen, so no list tells.
  Object.assign(find('p1'), { status: 'rejected', reviewed_at: serverTime() });
  await assert.rejects(page.approve('number'), { code: 'ERR_KYC_INCOMPLETE' });
  assert.match(dict.errors.ERR_KYC_INCOMPLETE, /photo of this ID is missing or was refused/);
});

// ---------------------------------------------------------------------------
// The other half was decided since the ID was opened, and the page shows it as waiting.
// ---------------------------------------------------------------------------

const written = ({ sent }) => sent('decide_kyc_step').length + sent('reopen_kyc_step').length;

test('a colleague has decided the other half meanwhile: nothing goes by the old picture', async () => {
  // Approved meanwhile: refused as expired, the photo alone would leave them with a number that they
  // cannot change, and so with a new ID that they cannot send.
  for (const [which, other] of [['photo', 'n1'], ['number', 'p1']]) {
    for (const status of ['verified', 'rejected']) {
      for (const act of [(page) => page.approve(which), ...['docUnreadable', 'docExpired', 'mismatch', 'other'].map((reason) => (page) => page.refuse(which, reason))]) {
        const all = server({ number: 'in_review', photo: 'in_review' });
        const page = await all.open();
        Object.assign(all.find(other), { status, reviewed_at: serverTime(), reviewer_id: 'officer-2' });
        const before = all.standing();
        await assert.rejects(act(page), (e) => ['ERR_ILLEGAL_TRANSITION', 'ERR_ALREADY_REVIEWED'].includes(e.code), `${which}, ${status}`);
        assert.deepEqual(all.standing(), before, `${which}, ${status}`);
      }
    }
  }
  assert.match(dict.errors.ERR_ILLEGAL_TRANSITION, /already moved on/);
});

test('this officer has decided the other half and the answer was lost: the same', async () => {
  for (const decide of [(page) => page.approve('number'), (page) => page.refuse('number', 'mismatch')]) {
    const all = server({ number: 'in_review', photo: 'in_review' });
    const page = await all.open();
    all.state.lose.push({ name: 'decide_kyc_step', how: 'answer is lost' });
    await assert.rejects(decide(page), { code: 'ERR_NETWORK' });
    assert.equal(page.seen.number.status, 'in_review', 'nobody told the page');
    // They leave it at that and go on with the photo.
    const before = written(all);
    await assert.rejects(page.approve('photo'), { code: 'ERR_ILLEGAL_TRANSITION' });
    assert.equal(written(all), before);
    await assert.rejects(page.refuse('photo', 'docExpired'), { code: 'ERR_ALREADY_REVIEWED' });
    assert.equal(all.standing()[1], 'p1 in_review');
  }
});

// ---------------------------------------------------------------------------
// The person is asked for the whole ID, so both halves are refused (src/lib/idDecisions.ts).
// ---------------------------------------------------------------------------

const refusedFor = (key) => [`n1 rejected ${key}`, `p1 rejected ${key}`];
/** Every ID of which both halves stand, and the presses that refuse it whole. */
const WHOLE = [
  ['number', 'docUnreadable', 'kycRejectDocUnreadable'],
  ['number', 'docExpired', 'kycRejectDocExpired'],
  ['photo', 'docExpired', 'kycRejectDocExpired'],
].flatMap((press) => ['in_review', 'verified'].flatMap((number) => ['in_review', 'verified'].map((photo) => [...press, { number, photo }])));

test('one press refuses both, the number first', async () => {
  for (const [which, reason, key, halves] of WHOLE) {
    const text = `the ${which}, ${reason}, ${halves.number} and ${halves.photo}`;
    const { names, open, sent, standing, state } = server(halves);
    const page = await open();
    const { reviewedAt } = page.seen.number;
    const before = names().length;
    await page.refuse(which, reason);
    assert.deepEqual(standing(), refusedFor(key), text);
    assert.deepEqual([page.seen.number.status, page.seen.photo.status], ['rejected', 'rejected'], text);
    const calls = state.calls.slice(before).filter(([name]) => /^(decide|reopen)_kyc_step$/.test(name));
    const call = (status) => (status === 'verified' ? 'reopen_kyc_step' : 'decide_kyc_step');
    assert.deepEqual(calls.map(([name, args]) => [name, args.p_step_id]), [[call(halves.number), 'n1'], [call(halves.photo), 'p1']], text);
    assert.equal(new Set(calls.map(([, args]) => args.p_idempotency_key)).size, 2, text);
    if (halves.number === 'verified') assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, reviewedAt, text);
    // Looked at again before the first thing is written.
    assert.equal(names().slice(before)[0], 'kyc_review_queue', text);
  }
});

test('any other reason leaves the other half as it is', async () => {
  for (const [which, reasons] of [['photo', ['docUnreadable', 'mismatch', 'other']], ['number', ['mismatch', 'other']]]) {
    for (const reason of reasons) {
      for (const status of ['in_review', 'verified']) {
        const { open, standing } = server({ number: status, photo: status });
        await (await open()).refuse(which, reason);
        const [mine, other] = which === 'number' ? [0, 1] : [1, 0];
        assert.match(standing()[mine], / rejected /, `${which}, ${reason}`);
        assert.match(standing()[other], new RegExp(`${status}$`), `${which}, ${reason}`);
      }
    }
  }
});

test('a half that is refused already is not refused again, and nobody reads that it was', async () => {
  const { names, open, standing } = server({ number: 'rejected', photo: 'rejected' });
  const page = await open();
  const before = names().length;
  await assert.rejects(page.refuse('photo', 'mismatch'), { code: 'ERR_ILLEGAL_TRANSITION' });
  await assert.rejects(page.refuse('number', 'docExpired'), { code: 'ERR_ILLEGAL_TRANSITION' });
  assert.deepEqual([names().length, standing()], [before, ['n1 rejected', 'p1 rejected']]);
});

test('whichever of the two calls is lost, the next press brings both to an end', async () => {
  for (const [which, reason, key, halves] of WHOLE) {
    for (const nth of [1, 2]) {
      for (const how of ['never arrives', 'answer is lost']) {
        const text = `the ${which}, ${reason}, ${halves.number} and ${halves.photo}, call ${nth} ${how}`;
        const { open, sent, standing, state } = server(halves);
        const page = await open();
        const [first, second] = [halves.number, halves.photo].map((status) => (status === 'verified' ? 'reopen_kyc_step' : 'decide_kyc_step'));
        const name = nth === 1 ? first : second;
        state.lose.push({ name, call: nth === 2 && first === second ? 2 : 1, how });
        await assert.rejects(page.refuse(which, reason), { code: 'ERR_NETWORK' }, text);
        // In between nothing has changed, or the photo is still with an officer. A refused photo beside a
        // number that stands would be on nobody's list.
        const [number, photo] = standing();
        assert.ok(!(photo.startsWith('p1 rejected') && !number.startsWith('n1 rejected')), text);
        // What did happen is on the page, whatever came of the second call.
        assert.equal(page.seen.number.status, nth === 2 ? 'rejected' : halves.number, text);
        // The dialog is still open, or the officer presses the button that is left.
        await page.refuse(page.seen.number.status === 'rejected' ? 'photo' : which, reason);
        assert.deepEqual(standing(), refusedFor(key), text);
        for (const step of ['n1', 'p1']) {
          const keys = [...sent('decide_kyc_step'), ...sent('reopen_kyc_step')].filter((args) => args.p_step_id === step).map((args) => args.p_idempotency_key);
          assert.equal(new Set(keys).size, 1, `${text}: the same key each time`);
        }
      }
    }
  }
});

test('a number approved in this very opening goes along too, by its own time', async () => {
  for (const how of [undefined, 'never arrives', 'answer is lost']) {
    const { find, open, sent, standing, state } = server({ number: 'in_review', photo: 'in_review' });
    const page = await open();
    await page.approve('number');
    const approvedAt = find('n1').reviewed_at;
    assert.equal(page.seen.number.reviewedAt, undefined, 'nobody told the page when');
    if (how) {
      state.lose.push({ name: 'reopen_kyc_step', how });
      await assert.rejects(page.refuse('photo', 'docExpired'), { code: 'ERR_NETWORK' });
      assert.equal(page.seen.number.reviewedAt, approvedAt, 'read from the list of decisions, and kept');
    }
    await page.refuse('photo', 'docExpired');
    assert.deepEqual(standing(), refusedFor('kycRejectDocExpired'), String(how));
    assert.deepEqual([...new Set(sent('reopen_kyc_step').map((args) => `${args.p_idempotency_key} ${args.p_reviewed_at}`))].length, 1);
    assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, approvedAt);
  }
});

test('an approval given a moment ago is taken back by its own time', async () => {
  const { find, open, repository, sent, standing } = server({ number: 'in_review', photo: 'in_review' });
  const page = await open();
  await page.approve('photo');
  const approved = page.seen;
  const approvedAt = find('p1').reviewed_at;
  await page.refuse('photo', 'docUnreadable');
  assert.equal(sent('reopen_kyc_step')[0].p_reviewed_at, approvedAt);
  assert.deepEqual(standing(), ['n1 in_review', 'p1 rejected kycRejectDocUnreadable']);
  // Asked for once more by a page that knows nothing of it: there is no approval left.
  const again = refuseId(repository, approved, 'photo', 'docUnreadable', { keyOf: () => 'another', onStep() {} });
  await assert.rejects(again, { code: 'ERR_DECIDED_AGAIN' });
});

test("nobody takes back an approval they did not see: a colleague's stays", async () => {
  const { find, open, standing } = server({ number: 'in_review', photo: 'in_review' });
  const page = await open();
  page.seen = afterDecision(page.seen, 'number', 'approved');
  Object.assign(find('n1'), { status: 'verified', reviewed_at: serverTime(), reviewer_id: 'officer-2' });
  await assert.rejects(page.refuse('photo', 'docExpired'), { code: 'ERR_DECIDED_AGAIN' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 in_review']);
});

test('nothing is taken back over a half that was replaced meanwhile', async () => {
  for (const [number, photo, which, sentAgain] of [
    ['verified', 'in_review', 'photo', 'p1'],
    ['verified', 'in_review', 'number', 'p1'],
    ['in_review', 'verified', 'photo', 'n1'],
    ['verified', 'rejected', 'number', 'p1'],
  ]) {
    const all = server({ number, photo });
    const page = await all.open();
    Object.assign(all.find(sentAgain), { status: 'in_review', submitted_at: '2026-12-31T09:00:00+00:00' });
    await assert.rejects(page.refuse(which, 'docExpired'), { code: 'ERR_SENT_AGAIN' }, `${number}, ${photo}, ${which}`);
    assert.equal(written(all), 0);
  }
});

test('a press that takes an approval back asks for the code before it writes anything', async () => {
  const all = server({ number: 'in_review', photo: 'verified', codeAgeMs: 301_000 });
  const seen = {
    personId: PERSON, numberOnFile: true, numberOnAnotherAccount: false,
    number: { stepId: 'n1', status: 'in_review', submittedAt: new Date('2026-12-28T09:00:00.000Z') },
    photo: { stepId: 'p1', status: 'verified', reviewedAt: all.find('p1').reviewed_at, uploadRefs: [`${PERSON}/front.jpg`] },
  };
  const press = { keyOf: (call) => call, onStep: () => assert.fail('nothing was done') };
  await assert.rejects(refuseId(all.repository, seen, 'number', 'docUnreadable', press), { code: 'ERR_REAUTH_REQUIRED' });
  assert.deepEqual(all.names(), []);
});

// ---------------------------------------------------------------------------
// A suspended provider. The server keeps the approval of the number for everybody but a super admin,
// with the code it has for "decided again" and the detail `suspended` (20261231210100).
// ---------------------------------------------------------------------------

const LATER = new Date(Date.now() + 30 * 86_400_000).toISOString();

test('the number of a suspended provider was not "decided again": it stays, and the page says why', async () => {
  const { open, repository, sent, standing, state } = server({ number: 'verified', photo: 'verified' });
  state.suspendedUntil = LATER;
  const page = await open();
  assert.deepEqual(page.seen.suspendedUntil, new Date(LATER), 'the officer sees it before they press');
  await assert.rejects(repository.takeBack('n1', page.seen.number.reviewedAt, 'mismatch', 'key'), { code: 'ERR_NUMBER_KEPT' });
  await assert.rejects(page.refuse('number', 'mismatch'), { code: 'ERR_NUMBER_KEPT' });
  // A photo that has run out takes the number along, so nothing at all is changed.
  await assert.rejects(page.refuse('photo', 'docExpired'), { code: 'ERR_NUMBER_KEPT' });
  assert.deepEqual(standing(), ['n1 verified', 'p1 verified']);
  assert.ok(sent('reopen_kyc_step').every((args) => args.p_step_id === 'n1'));
  assert.match(dict.errors.ERR_NUMBER_KEPT, /only a super admin can take back the approval of the ID number/);
  assert.doesNotMatch(dict.errors.ERR_NUMBER_KEPT, /decided again/);
  // For any other reason the photo is taken back as always.
  await page.refuse('photo', 'docUnreadable');
  assert.deepEqual(standing(), ['n1 verified', 'p1 rejected kycRejectDocUnreadable']);
  // The plain refusal is still the other one.
  state.suspendedUntil = null;
  await assert.rejects(repository.takeBack('n1', 'another time', 'mismatch', 'key-2'), { code: 'ERR_DECIDED_AGAIN' });
});

test('suspended since the ID was opened: nobody takes the number back before the page has asked', async () => {
  for (const superAdmin of [false, true]) {
    for (const [which, reason] of [['number', 'mismatch'], ['photo', 'docExpired']]) {
      const { open, sent, standing, state } = server({ number: 'verified', photo: 'verified' });
      const page = await open();
      assert.equal(page.seen.suspendedUntil, undefined);
      Object.assign(state, { suspendedUntil: LATER, superAdmin });
      await assert.rejects(page.refuse(which, reason), (e) => {
        assert.deepEqual([e.code, e.details], ['ERR_NUMBER_KEPT', new Date(LATER)]);
        return true;
      });
      assert.deepEqual([standing(), sent('reopen_kyc_step')], [['n1 verified', 'p1 verified'], []]);
      // Now it is on the page, and a super admin who presses again has read it.
      page.seen = { ...page.seen, suspendedUntil: new Date(LATER) };
      if (superAdmin) await page.refuse(which, reason);
      else await assert.rejects(page.refuse(which, reason), { code: 'ERR_NUMBER_KEPT' });
      assert.equal(standing()[0], superAdmin ? `n1 rejected ${which === 'number' ? 'kycRejectMismatch' : 'kycRejectDocExpired'}` : 'n1 verified');
    }
  }
});

test('a number that waits is refused at any time, and a suspension that is over changes nothing', async () => {
  const waits = server({ number: 'in_review', photo: 'verified' });
  waits.state.suspendedUntil = LATER;
  await (await waits.open()).refuse('number', 'docExpired');
  assert.deepEqual(waits.standing(), refusedFor('kycRejectDocExpired'));
  const over = server({ number: 'verified', photo: 'verified' });
  over.state.suspendedUntil = new Date(Date.now() - 1000).toISOString();
  const page = await over.open();
  assert.equal(page.seen.suspendedUntil, undefined);
  await page.refuse('number', 'mismatch');
  assert.deepEqual(over.standing(), ['n1 rejected kycRejectMismatch', 'p1 verified']);
});

test('the list of decisions says it of an approved number, and of nothing else', async () => {
  const { find, repository, state } = server({ number: 'verified', photo: 'verified' });
  state.suspendedUntil = LATER;
  const until = async () => (await repository.listDecided()).map((step) => [step.stepId, step.suspendedUntil]);
  assert.deepEqual(await until(), [['p1', undefined], ['n1', new Date(LATER)]]);
  assert.deepEqual(state.reads.at(-1)[0], [PERSON]);
  // With no approved number on the page there is nobody to ask about.
  find('n1').status = 'rejected';
  const reads = state.reads.length;
  assert.deepEqual(await until(), [['p1', undefined], ['n1', undefined]]);
  assert.equal(state.reads.length, reads);
});
