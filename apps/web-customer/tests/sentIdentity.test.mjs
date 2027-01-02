// One ID is sent, the one on the screen, whatever went wrong on the way (src/lib/sentIdentity.ts). A form
// without an answer can still arrive after the person has put the number right and sent again. It must
// not take the place of the corrected one.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, mock, test } from 'node:test';

import './support/site.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { forgetPersonInTab } = await import('../src/lib/session.ts');
const { IdPicture, SentIdentity } = await import('../src/lib/sentIdentity.ts');

const fail = (code, details) => {
  throw new AppError(code, { details });
};

/** What a tab keeps. Node has no `sessionStorage` of its own. */
function newTab() {
  const kept = {};
  Object.defineProperties(kept, {
    getItem: { value: (key) => kept[key] ?? null },
    setItem: { value: (key, value) => void (kept[key] = String(value)) },
    removeItem: { value: (key) => void delete kept[key] },
  });
  Object.defineProperty(globalThis, 'sessionStorage', { value: kept, configurable: true });
}
beforeEach(newTab);

const NOON = Date.UTC(2027, 0, 1, 12);

/**
 * What the page calls, answering as `submit_identity`, `submit_kyc_step` and `submit_kyc_for_review` do
 * (supabase/migrations, and private.idempotency_claim), over a connection that fails. `next` says what
 * becomes of the next calls, in their order:
 *   lost      never arrives
 *   late      the page hears nothing, and it arrives when the test says so
 *   unheard   is done, and the answer is lost
 *   dead      never arrives, and the page is never told
 *   silent    is done, and the page is never told
 *   a code    is refused, after the key was looked at, or before it with `{ code, details, first: true }`
 */
class Server {
  next = [];
  calls = [];
  /** Every form it took, in order. */
  taken = [];
  onFile = {};
  late = [];
  reviews = [];
  answers = new Map();
  /** How the number stands. Each one that is written waits for staff. */
  number = { status: 'in_review', attemptCount: 0 };

  async call(operation, input, key) {
    assert.ok(this.calls.length < 60, 'it goes round in circles');
    const fate = this.next.shift();
    this.calls.push({ operation, input, key });
    await null;
    switch (fate) {
      case 'lost':
        return fail('ERR_NETWORK');
      case 'dead':
        return new Promise(() => {});
      case 'late':
        this.late.push(() => this.done(operation, input, key));
        return fail('ERR_NETWORK');
      case 'unheard':
        this.done(operation, input, key);
        return fail('ERR_NETWORK');
      case 'silent':
        this.done(operation, input, key);
        return new Promise(() => {});
    }
    return this.done(operation, input, key, typeof fate === 'string' ? { code: fate } : fate);
  }

  done(operation, input, key, refusal) {
    if (refusal?.first) fail(refusal.code, refusal.details);
    const asked = JSON.stringify([operation, input]);
    const before = this.answers.get(key);
    if (before) return before.asked === asked ? before.answer() : fail('ERR_IDEMPOTENCY_KEY_REUSED');
    // A refused call uses no key up.
    if (refusal) fail(refusal.code, refusal.details);
    if (operation === 'review') this.reviews.push(key);
    else this.take(input, key);
    const answer = () => this.profile();
    this.answers.set(key, { asked, answer });
    return answer();
  }

  take(input, key) {
    const { kind, uploadRef, ...identity } = input;
    this.taken.push({ key, input });
    if (kind) this.onFile = { ...this.onFile, photoPath: uploadRef };
    else {
      this.onFile = { ...identity, photoPath: identity.photoPath ?? this.onFile.photoPath };
      this.number = { status: 'in_review', attemptCount: this.number.attemptCount + 1 };
    }
  }

  /** They were on their way all the time. Nobody hears the answers. */
  arrive() {
    for (const call of this.late.splice(0)) {
      try {
        call();
      } catch (error) {
        assert.ok(error instanceof AppError, error);
      }
    }
  }

  profile(more = {}) {
    const submittedAt = new Date(NOON + this.taken.length * 60_000);
    const step = (kind, more) => ({ kind, status: 'in_review', required: true, attemptCount: 1, submittedAt, ...more });
    return {
      userId: 'user-1',
      steps: [step('government_id', { idType: 'nin', ...this.number }), step('id_document_capture')],
      overallStatus: 'in_progress',
      submittedForReviewAt: this.reviews.length > 0 ? submittedAt : undefined,
      ...more,
    };
  }

  submitIdentity = (input, key) => this.call('identity', input, key);
  submitStep = (input, key) => this.call('step', input, key);
  submitForReview = (key) => this.call('review', null, key);
}

/** Who is signed in, and how the page hears of it. */
class Session {
  userId = 'user-1';
  listeners = new Set();
  watch = (onChange) => {
    this.listeners.add(onChange);
    onChange(this.userId);
    return () => this.listeners.delete(onChange);
  };
  becomes(userId) {
    this.userId = userId;
    this.listeners.forEach((listener) => listener(userId));
  }
}

const nin = (idNumber, photoPath = 'user-1/front.jpg') => ({ idType: 'nin', idNumber, photoPath });
const FIRST = nin('12345678901');
const RIGHT = nin('12345678902');
const PHOTO = { kind: 'id_document_capture', uploadRef: 'user-1/alone.jpg' };
/** Everything a person can change after a failure, and a photo sent alone. */
const FORMS = [
  FIRST,
  RIGHT,
  nin('12345678901', 'user-1/again.jpg'),
  { ...nin('B12345678'), idType: 'passport', issuingCountry: 'GH' },
  { ...FIRST, firstName: 'Ada', lastName: 'Obi', dateOfBirth: '1990-03-07' },
  PHOTO,
];

function open(server = new Server()) {
  const session = new Session();
  const sent = new SentIdentity(server);
  const tap = (input, { picture, openedOn = server.profile() } = {}) =>
    sent.send({ openedOn, picture, form: () => input, person: session.userId, watchSession: session.watch });
  return { server, session, sent, tap };
}

/** What is on file after this form, whatever was there before. */
function assertOnFile(server, input, message) {
  const { kind, uploadRef, ...identity } = input;
  const wanted = kind ? { photoPath: uploadRef } : identity;
  for (const [answer, value] of Object.entries(wanted)) assert.equal(server.onFile[answer], value, message);
  if (!kind) assert.equal(server.onFile.idType, identity.idType, message);
}

/** The server wrote one form for one key, so of all those without an answer it took one at most. */
function assertOneForEachKey(server) {
  const keys = server.taken.map(({ key }) => key);
  assert.equal(new Set(keys).size, keys.length);
}

test('a first form that arrives after the corrected one is turned away', async () => {
  for (const wrong of FORMS) {
    for (const right of FORMS) {
      if (right === wrong) continue;
      const { server, tap } = open();
      server.next = ['late', 'late'];
      assert.equal((await tap(wrong)).how, 'failed');
      const outcome = await tap(right);
      assert.deepEqual([outcome.how, outcome.earlier], ['sent', false]);
      // Two minutes later the line comes back to life.
      server.arrive();
      assert.equal(server.taken.length, 1);
      assertOnFile(server, right);
    }
  }
});

test('a first form that is on file already makes room for the corrected one', async () => {
  for (const wrong of FORMS) {
    for (const right of FORMS) {
      if (right === wrong) continue;
      const { server, tap } = open();
      server.next = ['unheard', 'lost'];
      assert.equal((await tap(wrong)).how, 'failed');
      const outcome = await tap(right);
      // The page reads the list again: something is on file that nobody was told about.
      assert.deepEqual([outcome.how, outcome.earlier], ['sent', true]);
      assert.equal(server.taken.length, 2);
      assertOnFile(server, right);
      assertOneForEachKey(server);
    }
  }
});

test('the same form again is the same form: it is written once and counts once', async () => {
  for (const input of FORMS) {
    for (const fates of [['lost', 'lost'], ['unheard', 'lost'], ['late', 'unheard'], ['lost', 'late']]) {
      const { server, tap } = open();
      server.next = [...fates];
      assert.equal((await tap(input)).how, 'failed');
      const outcome = await tap(input);
      assert.deepEqual([outcome.how, outcome.earlier], ['sent', false]);
      server.arrive();
      assert.equal(server.taken.length, 1, fates.join());
      assert.equal(new Set(server.calls.map(({ key }) => key)).size, 1);
    }
  }
});

// Every way in which three taps can go wrong, with what is late arriving after each tap or after all.
test('whatever goes wrong, the form on the screen is on file once its tap went through, and stays', async () => {
  const FATES = ['ok', 'lost', 'late', 'unheard', 'ERR_RATE_LIMITED'];
  const screens = [
    [FORMS[0], FORMS[1], FORMS[2]],
    [FORMS[0], FORMS[1], FORMS[0]],
    [FORMS[3], FORMS[5], FORMS[1]],
  ];
  let played = 0;
  for (const shown of screens) {
    for (let n = 0; n < FATES.length ** 4; n += 1) {
      const fates = [0, 1, 2, 3].map((i) => FATES[Math.floor(n / FATES.length ** i) % FATES.length]);
      for (const arrival of ['after each tap', 'after all']) {
        newTab();
        const { server, tap } = open();
        server.next = fates.map((fate) => (fate === 'ok' ? undefined : fate));
        for (const input of shown) {
          const outcome = await tap(input);
          if (arrival === 'after each tap') server.arrive();
          if (outcome.how !== 'sent') continue;
          server.arrive();
          assertOnFile(server, input, `${fates.join()}, ${arrival}`);
          assertOneForEachKey(server);
          played += 1;
          break;
        }
      }
    }
  }
  assert.ok(played > 3000, String(played));
});

// A refusal undoes everything the call did, the use of the key as well. A form before it may still come.
test('a correction that is refused leaves the key to the next one', async () => {
  for (const refusal of ['ERR_IDENTITY_ALREADY_REGISTERED', 'ERR_RATE_LIMITED', { code: 'ERR_INVALID_ARGUMENT', details: 'id_number', first: true }]) {
    for (const meanwhile of [false, true]) {
      const { server, tap } = open();
      server.next = ['late', 'lost', refusal];
      await tap(FIRST);
      const refused = await tap(RIGHT);
      assert.deepEqual([refused.how, refused.earlier], ['failed', false]);
      if (meanwhile) server.arrive();
      const third = nin('12345678903');
      const outcome = await tap(third);
      assert.deepEqual([outcome.how, outcome.earlier], ['sent', meanwhile]);
      server.arrive();
      assertOnFile(server, third);
      assertOneForEachKey(server);
    }
  }
});

test('a correction that is refused after the earlier form was found on file says both', async () => {
  const { server, tap } = open();
  server.next = ['unheard', 'lost', undefined, { code: 'ERR_INVALID_ARGUMENT', details: 'photo_path' }];
  await tap({ ...nin('B12345678'), photoPath: undefined, idType: 'passport' });
  const outcome = await tap({ ...RIGHT, photoPath: undefined });
  assert.deepEqual([outcome.how, outcome.earlier, outcome.error.details], ['failed', true, 'photo_path']);
});

test('after a form that was taken the next one is another one', async () => {
  const { server, tap } = open();
  await tap(FIRST);
  // Refused by staff, for instance. The same answers would otherwise get the old answer back.
  await tap(FIRST);
  assert.equal(server.taken.length, 2);
  // Also on a page that was loaded again in between.
  await open(server).tap(FIRST);
  assert.equal(server.taken.length, 3);
  assertOneForEachKey(server);
  assert.equal(server.calls.length, 3);
});

test('three forms: the second is still on its way when the third is taken, and is turned away', async () => {
  const { server, tap } = open();
  // The first is on file, which the second finds out, and then the line breaks again.
  server.next = ['unheard', 'lost', undefined, 'late', 'lost'];
  assert.equal((await tap(FIRST)).how, 'failed');
  const second = await tap(RIGHT);
  assert.deepEqual([second.how, second.earlier], ['failed', true]);
  // In a form that was opened again, with the first one on the page.
  const third = nin('12345678903');
  assert.equal((await tap(third)).how, 'sent');
  server.arrive();
  assertOnFile(server, third);
  assert.deepEqual(server.taken.map(({ input }) => input), [FIRST, third]);
});

// Under the key from before, the server would repeat its old answer and write nothing. Nobody would
// look at the number, and the page would say "rejected" to somebody who has just sent it.
test('a number that got there in silence and was refused since, sent again as it is, is written again', async () => {
  const { server, tap } = open();
  const alone = { idType: 'nin', idNumber: '12345678901' };
  const before = server.profile();
  server.next = ['unheard', 'unheard'];
  assert.equal((await tap(alone)).how, 'failed');
  server.number.status = 'rejected';

  // The form was open all the time: the person has not read yet that it was refused, and does now.
  const unread = open(server);
  const told = await unread.tap(alone, { openedOn: before });
  assert.deepEqual([told.how, told.profile.steps[0].status], ['sent', 'rejected']);
  assert.equal(server.taken.length, 1);

  newTab();
  server.next = ['unheard', 'unheard'];
  await unread.tap(alone);
  server.number.status = 'rejected';
  // Opened again since, so they have read it and send the same number once more.
  const outcome = await unread.tap(alone);
  assert.deepEqual([outcome.how, outcome.profile.steps[0].status], ['sent', 'in_review']);
  assert.equal(server.taken.length, 3);
  assertOneForEachKey(server);
});

test('an old answer is left alone after signing out, and a photo sent alone is never one', async () => {
  const { server, session, tap } = open();
  const alone = { idType: 'nin', idNumber: '12345678901' };
  server.next = ['unheard', 'unheard'];
  await tap(alone);
  server.number.status = 'rejected';
  const sending = tap(alone);
  session.becomes(null);
  assert.deepEqual(await sending, { how: 'over' });
  assert.equal(server.calls.length, 3);

  // Its number was refused, and nobody has sent another one.
  const other = open();
  other.server.number = { status: 'rejected', attemptCount: 1 };
  const outcome = await other.tap(PHOTO);
  assert.deepEqual([outcome.how, outcome.earlier, other.server.calls.length], ['sent', false, 1]);
});

test('a server that calls every key used ends the tap', async () => {
  const { server, tap } = open();
  server.next = ['ERR_IDEMPOTENCY_KEY_REUSED', 'ERR_IDEMPOTENCY_KEY_REUSED'];
  const outcome = await tap(FIRST);
  assert.deepEqual([outcome.how, outcome.error.code], ['failed', 'ERR_IDEMPOTENCY_KEY_REUSED']);
  assert.equal(new Set(server.calls.map(({ key }) => key)).size, 2);
});

test('a page that is loaded again after the failure still knows the key, until the person signs out', async () => {
  const { server, tap } = open();
  server.next = ['late', 'late'];
  await tap(FIRST);
  const again = open(server);
  assert.equal((await again.tap(RIGHT)).how, 'sent');
  server.arrive();
  assertOnFile(server, RIGHT);
  assert.equal(server.taken.length, 1);

  forgetPersonInTab();
  const next = open(new Server());
  await next.tap(FIRST);
  assert.ok(!server.calls.some(({ key }) => key === next.server.calls[0].key));
});

test('a browser that keeps nothing sends all the same', async () => {
  Object.defineProperty(globalThis, 'sessionStorage', {
    get: () => {
      throw new Error('refused');
    },
    configurable: true,
  });
  const { server, tap } = open();
  server.next = ['late', 'late'];
  await tap(FIRST);
  assert.equal((await tap(RIGHT)).how, 'sent');
  server.arrive();
  assertOnFile(server, RIGHT);
});

test('a call without an answer is made once more with the same key, and a refusal is an answer', async () => {
  const { server, tap } = open();
  server.next = ['unheard'];
  assert.equal((await tap(FIRST)).how, 'sent');
  assert.equal(server.calls.length, 2);
  assert.equal(server.calls[0].key, server.calls[1].key);
  assert.equal(server.taken.length, 1);

  // What the database could not finish, and what no code came with.
  for (const nothing of [new AppError('ERR_UNKNOWN', { details: '57014' }), new SyntaxError('Unexpected end of JSON input')]) {
    const broken = open();
    const real = broken.server.submitIdentity;
    let first = true;
    broken.server.submitIdentity = async (...call) => {
      if (!first) return real(...call);
      first = false;
      throw nothing;
    };
    assert.equal((await broken.tap(FIRST)).how, 'sent');
  }

  for (const code of ['ERR_IDENTITY_ALREADY_REGISTERED', 'ERR_RATE_LIMITED', 'ERR_UPLOAD_NOT_FOUND', 'ERR_UNAUTHENTICATED']) {
    const refused = open();
    refused.server.next = [code];
    const outcome = await refused.tap(FIRST);
    assert.deepEqual([outcome.how, outcome.error.code, outcome.uploaded], ['failed', code, true]);
    assert.equal(refused.server.calls.length, 1, code);
  }
});

test('staff who decided meanwhile are no failure of the form', async () => {
  const { server, tap } = open();
  server.next = ['ERR_KYC_STEP_INVALID'];
  assert.deepEqual(await tap(FIRST), { how: 'checked', earlier: false });
});

/** Lets everything happen that does not wait for the clock. */
const settle = async () => {
  for (let i = 0; i < 20; i += 1) await new Promise((done) => setImmediate(done));
};

test('a line that has died ends after a minute and a half, and the form is free again', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  for (const fate of ['dead', 'silent']) {
    newTab();
    const { server, sent, tap } = open();
    server.next = [fate, fate];
    let outcome;
    void tap(FIRST).then((result) => (outcome = result));
    await settle();
    assert.equal(sent.onItsWay().trip, 'sending');
    t.mock.timers.tick(59_999);
    await settle();
    assert.equal(server.calls.length, 1);
    t.mock.timers.tick(1);
    await settle();
    assert.equal(server.calls.length, 2);
    t.mock.timers.tick(29_999);
    await settle();
    assert.equal(outcome, undefined);
    t.mock.timers.tick(1);
    await settle();
    assert.deepEqual([outcome.how, outcome.error.code], ['failed', 'ERR_NETWORK']);
    assert.equal(sent.onItsWay().trip, null);
    assert.equal((await tap(RIGHT)).how, 'sent');
    assertOnFile(server, RIGHT);
  }
});

// ---------------------------------------------------------------------------
// The picture
// ---------------------------------------------------------------------------

/** A store that keeps every upload waiting until the test lets it through. */
class Store {
  uploads = [];
  upload = () =>
    new Promise((resolve, reject) => {
      const path = `user-1/copy-${this.uploads.length + 1}.jpg`;
      this.uploads.push({ arrives: () => resolve(path), fails: (code) => reject(new AppError(code)) });
    });
  picture = () => new IdPicture(new File(['x'], 'id.jpg', { type: 'image/jpeg' }), this.upload);
}

const withPicture = ({ server, sent, session }, picture, number = '12345678901') =>
  sent.send({
    openedOn: server.profile(),
    picture,
    form: (path) => nin(number, path),
    person: session.userId,
    watchSession: session.watch,
  });

test('a picture goes up once, however often its form is sent', async () => {
  const page = open();
  const store = new Store();
  const picture = store.picture();
  page.server.next = ['lost', 'lost', 'ERR_RATE_LIMITED'];
  const first = withPicture(page, picture);
  await settle();
  assert.equal(page.sent.onItsWay().trip, 'uploading');
  store.uploads[0].arrives();
  assert.equal((await first).how, 'failed');
  assert.equal((await withPicture(page, picture)).how, 'failed');
  assert.equal((await withPicture(page, picture)).how, 'sent');
  assert.equal(store.uploads.length, 1);
  assert.deepEqual(new Set(page.server.calls.map(({ input }) => input.photoPath)), new Set(['user-1/copy-1.jpg']));
});

test('a picture that arrives after its two minutes counts, and keeps its place', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const page = open();
  const store = new Store();
  const picture = store.picture();
  const first = withPicture(page, picture);
  await settle();
  t.mock.timers.tick(120_000);
  const late = await first;
  assert.deepEqual([late.how, late.uploaded, late.error.code], ['failed', false, 'ERR_NETWORK']);
  assert.equal(page.server.calls.length, 0);

  // The next tap sends another copy, and takes the one that gets there first.
  const second = withPicture(page, picture);
  await settle();
  assert.equal(store.uploads.length, 2);
  store.uploads[0].arrives();
  assert.equal((await second).how, 'sent');
  assert.equal(page.server.onFile.photoPath, 'user-1/copy-1.jpg');
  // The other copy comes too, and changes nothing.
  store.uploads[1].arrives();
  await settle();
  assert.equal(await picture.arrival(), 'user-1/copy-1.jpg');
});

test('a picture that is turned away is a failure before anything was sent', async () => {
  const page = open();
  const store = new Store();
  const picture = store.picture();
  const first = withPicture(page, picture);
  await settle();
  store.uploads[0].fails('ERR_PERMISSION_DENIED');
  const outcome = await first;
  assert.deepEqual([outcome.how, outcome.uploaded, outcome.error.code], ['failed', false, 'ERR_PERMISSION_DENIED']);
  assert.equal(page.server.calls.length, 0);
});

// ---------------------------------------------------------------------------
// Somebody signs out
// ---------------------------------------------------------------------------

test('once the person has signed out nothing more is sent, whoever signs in next', async () => {
  for (const next of [[null], [null, 'user-2'], [null, 'user-1'], ['user-2']]) {
    // While the picture goes up.
    const page = open();
    const store = new Store();
    const sending = withPicture(page, store.picture());
    await settle();
    next.forEach((userId) => page.session.becomes(userId));
    store.uploads[0].arrives();
    assert.deepEqual(await sending, { how: 'over' });
    assert.equal(page.server.calls.length, 0, String(next));

    // While the form waits for its answer: no second call, and nobody hears of it.
    const other = open();
    const real = other.server.submitIdentity;
    other.server.submitIdentity = async (...call) => {
      next.forEach((userId) => other.session.becomes(userId));
      return real(...call);
    };
    for (const fate of ['lost', 'unheard', undefined, 'ERR_RATE_LIMITED', 'ERR_IDEMPOTENCY_KEY_REUSED']) {
      other.session.becomes('user-1');
      other.server.next = [fate];
      other.server.calls = [];
      assert.deepEqual(await other.tap(FIRST), { how: 'over' }, `${next}, ${fate}`);
      assert.equal(other.server.calls.length, 1);
    }
    assert.equal(other.session.listeners.size, 0);
  }
});

test('who is signed in may be told a moment later', async () => {
  const { server, sent } = open();
  let tell;
  const sending = sent.send({
    openedOn: server.profile(),
    form: () => FIRST,
    watchSession: (onChange) => ((tell = onChange), () => {}),
  });
  tell('user-1');
  tell('user-1');
  assert.equal((await sending).how, 'sent');
  assert.equal(server.taken.length, 1);
});

// ---------------------------------------------------------------------------
// What the page shows, and the hand-over
// ---------------------------------------------------------------------------

test('the page hears how far it is, and a second press is the same tap', async () => {
  const page = open();
  const store = new Store();
  const seen = [];
  const stop = page.sent.onChange(() => seen.push(page.sent.onItsWay().trip));
  const first = withPicture(page, store.picture());
  const second = withPicture(page, store.picture(), '999');
  await settle();
  store.uploads[0].arrives();
  assert.equal(await first, await second);
  assert.equal(store.uploads.length, 1);
  assert.deepEqual(seen, ['uploading', 'sending', null]);
  stop();

  page.sent.sayLost();
  assert.deepEqual(page.sent.onItsWay(), { trip: null, lost: true });
  page.sent.forgetLost();
  assert.deepEqual(page.sent.onItsWay(), { trip: null, lost: false });
  page.sent.sayLost();
  await page.tap(FIRST);
  assert.equal(page.sent.onItsWay().lost, false);
  assert.equal(seen.length, 3);
});

test('the browser asks before it closes the tab, and only while something is on its way', async () => {
  const listeners = new Set();
  globalThis.window = {
    addEventListener: (type, listener) => type === 'beforeunload' && listeners.add(listener),
    removeEventListener: (type, listener) => listeners.delete(listener),
  };
  try {
    const { server, tap } = open();
    const real = server.submitIdentity;
    server.submitIdentity = (...call) => {
      const event = { prevented: false, preventDefault: () => (event.prevented = true) };
      listeners.forEach((listener) => listener(event));
      assert.equal(event.prevented, true);
      return real(...call);
    };
    await tap(FIRST);
    assert.equal(listeners.size, 0);
  } finally {
    delete globalThis.window;
  }
});

test('the server is told once that everything is there', async () => {
  const { server, sent } = open();
  const profile = server.profile();
  const [told, again] = await Promise.all([sent.handOver(profile), sent.handOver(profile)]);
  assert.ok(told.submittedForReviewAt);
  assert.equal(again, undefined);
  assert.equal(await sent.handOver(profile), undefined);
  assert.equal(server.reviews.length, 1);
});

test('a hand-over that got lost is made again with its own key, and a new sending gets another', async (t) => {
  const { server, sent } = open();
  const profile = server.profile();
  server.next = ['lost', 'ERR_KYC_INCOMPLETE', 'unheard'];
  for (let i = 0; i < 3; i += 1) assert.equal(await sent.handOver(profile), undefined);
  assert.ok(await sent.handOver(profile));
  assert.equal(server.reviews.length, 1);
  assert.equal(new Set(server.calls.map(({ key }) => key)).size, 1);

  // Refused and sent anew.
  const later = { ...profile, steps: profile.steps.map((step) => ({ ...step, submittedAt: new Date(NOON + 1) })) };
  server.calls = [];
  const first = await sent.handOver(later);
  assert.ok(first);
  assert.equal(server.reviews.length, 2);

  t.mock.timers.enable({ apis: ['setTimeout'] });
  const dead = open();
  dead.server.next = ['dead'];
  const quiet = dead.sent.handOver(dead.server.profile());
  await settle();
  t.mock.timers.tick(60_000);
  assert.equal(await quiet, undefined);
});

// The server works the standing out again on every such call, which could take an approval away.
test('nothing is handed over for somebody verified, or while something is missing', async () => {
  const { server, sent } = open();
  const [number, photo] = server.profile().steps;
  for (const profile of [
    server.profile({ overallStatus: 'verified' }),
    server.profile({ steps: [number, { ...photo, status: 'not_started', submittedAt: undefined }] }),
    server.profile({ steps: [{ ...number, submittedAt: undefined }, { ...photo, submittedAt: undefined }] }),
    server.profile({ submittedForReviewAt: new Date(NOON + 60_000) }),
  ]) {
    assert.equal(await sent.handOver(profile), undefined);
  }
  assert.equal(server.calls.length, 0);
});

test.after(() => mock.reset());
