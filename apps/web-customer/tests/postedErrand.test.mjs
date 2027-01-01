// One errand on the screen is one errand posted, as it stands there, whatever went wrong on the way
// (src/lib/postedErrand.ts, 2026-12-31). Before that, a pin moved after a failed tap was not where the
// errand went, and a corrected form left its first errand behind, which a time then posted as well.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import './support/site.mjs';

const { mockBehavior } = await import('../src/mocks/behavior.ts');
const { AppError } = await import('../src/mocks/errors.ts');
const { createMockDatabase } = await import('../src/mocks/fixtures.ts');
const { MockRequestRepository } = await import('../src/mocks/repos/requests.ts');
const { isTerminalJobStatus } = await import('../src/mocks/types.ts');
const { PostedErrand } = await import('../src/lib/postedErrand.ts');
const { mapSupabaseError } = await import('../src/lib/supabase/errors.ts');
const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseRequestRepository } = await import('../src/lib/supabase/requestRepository.ts');

const fail = (code) => {
  throw new AppError(code);
};

/** As cancel_request has them. */
const CANCELLABLE = ['draft', 'published', 'offers_received', 'negotiating', 'agreed'];

/** What the page gets instead of the answer to a call that was done. */
const ANSWER_LOST = {
  unheard: () => fail('ERR_NETWORK'),
  // By a server on the way.
  'cut off': () => {
    throw mapSupabaseError({ message: '<html>502 Bad Gateway</html>' });
  },
  // The errand could not be read back: the session ended, or it was refused.
  unread: () => fail('ERR_UNAUTHENTICATED'),
  hidden: () => fail('ERR_PERMISSION_DENIED'),
  // The page itself fell over the answer.
  broken: () => {
    throw new SyntaxError('Unexpected end of JSON input');
  },
};

/** An errand as the website reads it back: without the name of a custom service, the photos in any order. */
const asRow = ({ id, status, input: { customCategoryLabel: _, ...input } }) => ({
  isCustomCategory: false,
  ...input,
  mediaPaths: [...(input.mediaPaths ?? [])].reverse(),
  id,
  status,
});

/**
 * What the pages call, answering as the functions in supabase/migrations do, over a connection that
 * fails. `wrong` says what becomes of the next call of a kind, or of the tap's nth call: 'lost' never
 * arrives, 'signed out' is turned away at the door, 'swept' is done and the errand's time comes right
 * after it, a code is a refusal, and the others are in ANSWER_LOST.
 */
class Server {
  errands = [];
  wrong = {};
  calls = [];
  keys = { create: [], details: [], publish: [], cancel: [], read: [] };
  verified = true;
  /** Every errand counts, also a draft and one that is cancelled. */
  limit = Infinity;
  answers = new Map();
  refusal = undefined;

  get open() {
    return this.errands.filter(({ status }) => !isTerminalJobStatus(status));
  }

  get live() {
    return this.open.filter(({ status }) => status !== 'draft');
  }

  async call(kind, key, run) {
    assert.ok(this.calls.length < 50, 'it goes round in circles');
    const which = kind in this.wrong ? kind : this.calls.length;
    const wrong = this.wrong[which];
    delete this.wrong[which];
    this.calls.push(kind);
    this.keys[kind].push(key);
    await null;
    if (wrong === 'lost') fail('ERR_NETWORK');
    if (wrong === 'signed out') fail('ERR_UNAUTHENTICATED');
    this.refusal = wrong?.startsWith('ERR_') ? wrong : undefined;
    const answer = run();
    if (wrong === 'swept') this.sweep();
    ANSWER_LOST[wrong]?.();
    return answer;
  }

  /** private.idempotency_claim: a key gives its answer again before anything can be refused, and a
   * refused call uses none up. */
  once(key, asked, run) {
    const hash = JSON.stringify(asked);
    const before = this.answers.get(key);
    if (before) return before.hash === hash ? before.answer : fail('ERR_IDEMPOTENCY_KEY_REUSED');
    if (this.refusal) fail(this.refusal);
    const answer = run();
    this.answers.set(key, { hash, answer });
    return answer;
  }

  find(id) {
    return this.errands.find((errand) => errand.id === id) ?? fail('ERR_REQUEST_NOT_FOUND');
  }

  /** private.do_publish_request */
  publish(errand) {
    if (errand.status !== 'draft') fail('ERR_ILLEGAL_TRANSITION');
    if (!this.verified) fail('ERR_VERIFICATION_REQUIRED');
    errand.status = 'published';
  }

  /** private.publish_scheduled_requests, once every time there is has come near. */
  sweep() {
    const due = this.errands.filter(({ status, input }) => status === 'draft' && input.scheduledAt);
    if (this.verified) due.forEach((errand) => this.publish(errand));
  }

  createRequest(input, key) {
    return this.call('create', key, () => {
      // Not even the function is reached, however often this is sent.
      if (input.description === GARBLED.input.description) {
        throw mapSupabaseError({ code: '22P05', message: 'unsupported Unicode escape sequence', details: null });
      }
      // A key with another pin, note, photo or name of a custom service is not told apart here, and
      // gives the errand it has.
      const { categoryId, description, pickup, destination, urgency, scheduledAt } = input;
      const compared = [categoryId, description, pickup.label, destination?.label, urgency, scheduledAt];
      const id = this.once(key, compared, () => {
        if (this.errands.length >= this.limit) fail('ERR_RATE_LIMITED');
        this.errands.push({ id: `errand-${this.errands.length + 1}`, status: 'draft', input, business: null });
        return this.errands.at(-1).id;
      });
      return asRow(this.find(id));
    });
  }

  setRequestBusinessDetails({ requestId, ...business }, key) {
    return this.call('details', key, () => {
      // Nor is one with another phone number.
      this.once(key, [requestId, { ...business, onsiteContactPhone: undefined }], () => {
        const errand = this.find(requestId);
        if (errand.status !== 'draft') fail('ERR_ILLEGAL_TRANSITION');
        errand.business = business.organizationId === null ? null : business;
      });
    });
  }

  publishRequest(id, key) {
    return this.call('publish', key, () => {
      this.once(key, [id], () => this.publish(this.find(id)));
      return asRow(this.find(id));
    });
  }

  cancelRequest(id, reason, key) {
    return this.call('cancel', key, () => {
      this.once(key, [id, reason], () => {
        const errand = this.find(id);
        if (!CANCELLABLE.includes(errand.status)) fail('ERR_JOB_NOT_CANCELLABLE');
        Object.assign(errand, { status: 'cancelled', reason });
      });
      return asRow(this.find(id));
    });
  }

  getMyActiveJobs() {
    return this.call('read', undefined, () => this.open.map(asRow));
  }
}

const parcel = {
  categoryId: 'delivery',
  description: 'Collect a parcel',
  pickup: { label: 'The market', point: { latitude: 1, longitude: 1 } },
  destination: { label: 'The station', point: { latitude: 3, longitude: 3 } },
  urgency: 'standard',
};
const business = {
  organizationId: 'org-1',
  poReference: 'PO 7',
  onsiteContactName: 'A colleague',
  onsiteContactPhone: 'their number',
};
const SHOWN = { input: parcel };
const MOVED = { input: { ...parcel, pickup: { ...parcel.pickup, point: { latitude: 2, longitude: 2 } } } };
const REWORDED = { input: { ...parcel, description: 'Collect two parcels' } };
const NOTED = { input: { ...parcel, pickup: { ...parcel.pickup, landmarkNote: 'The blue gate' } } };
const REROUTED = { input: { ...parcel, destination: { ...parcel.destination, point: { latitude: 4, longitude: 4 } } } };
const PICTURED = { input: { ...parcel, mediaPaths: ['me/front.jpg', 'me/back.jpg'] } };
const ANOTHER = { input: { ...parcel, categoryId: 'repairs', description: 'Mend the kitchen tap' } };
const custom = { ...parcel, categoryId: 'custom', isCustomCategory: true, customCategoryLabel: 'Queueing' };
const CUSTOM = { input: custom };
const RENAMED = { input: { ...custom, customCategoryLabel: 'Standing in line' } };
/** What the screen may show after a tap that failed, other than SHOWN again. */
const CHANGED = [MOVED, REWORDED, NOTED, REROUTED, PICTURED, ANOTHER];
/** A text the database cannot hold. */
const GARBLED = { input: { ...parcel, description: 'Collect a parcel \u0000' } };
const FOR_BUSINESS = { ...SHOWN, business };
const NOBODY_THERE = { ...SHOWN, business: { ...business, onsiteContactName: '', onsiteContactPhone: '' } };
const OTHER_PHONE = { ...SHOWN, business: { ...business, onsiteContactPhone: 'another number' } };

/** Ask Suskii's card has one button and no business; the form has two buttons for one errand. */
const PAGES = {
  'the card': (errand, { input }) => errand.post(input),
  'the form': (errand, { input, business }, button) => errand[button](input, business),
};

/** The errand has no time, a time that comes after the last tap, or one that comes after every tap. */
const WHEN = ['at once', 'later', 'soon'];
const at = (when, { input, business }) => ({
  input: when === 'at once' ? input : { ...input, scheduledAt: new Date('2027-01-05T09:00:00Z') },
  business,
});

/** A page on which the first tap failed in this way, with the errand of that tap. */
async function afterFirst(screen, wrong, button = 'post') {
  const server = new Server();
  const errand = new PostedErrand(server);
  server.wrong = { ...wrong };
  await assert.rejects(errand[button](screen.input, screen.business));
  server.calls = [];
  return { server, errand, first: server.errands[0] };
}

/** Taps on one page, each [the screen, what goes wrong, the button], until one goes through: that one
 * opens the page of the errand. `missed` when something was to go wrong with a call nobody made. */
async function play(page, when, taps) {
  const server = new Server();
  const errand = new PostedErrand(server);
  const played = { server, missed: false };
  for (const [screen, wrong = {}, button = 'post'] of taps) {
    Object.assign(played, { shown: at(when, screen), button, id: undefined, error: undefined });
    Object.assign(server, { wrong: { ...wrong }, calls: [] });
    try {
      played.id = await PAGES[page](errand, played.shown, button);
    } catch (error) {
      played.error = error;
    }
    played.missed ||= Object.keys(server.wrong).length > 0;
    if (when === 'soon') server.sweep();
    // The customer may leave after any tap, and with a time a draft posts itself then.
    const posted = when === 'at once' ? server.live : server.open;
    assert.ok(posted.length <= 1, 'two errands are posted, or will be');
    if (played.id) break;
  }
  return played;
}

/** The errand on the screen of the last tap is there, once, and nothing else is. */
function assertOnlyThat({ server, shown, button = 'post', id, error }, message) {
  assert.ifError(error);
  server.sweep();
  const status = button === 'write' && !shown.input.scheduledAt ? 'draft' : 'published';
  const wanted = { id, status, input: shown.input, business: shown.business ?? null };
  assert.deepEqual(server.open, [wanted], message);
}

async function assertPosted(page, taps) {
  for (const when of WHEN) {
    const played = await play(page, when, taps);
    assert.ok(!played.missed, `${page}, ${when}: nothing went wrong`);
    assertOnlyThat(played, `${page}, ${when}`);
  }
}

const FIRST = {
  'refused when it was posted': [[SHOWN, { publish: 'ERR_CONTENT_NOT_ALLOWED' }]],
  'refused at once': [[SHOWN, { create: 'ERR_INVALID_ARGUMENT' }]],
  'signed out meanwhile': [[SHOWN, { create: 'signed out' }]],
  'the connection lost while it was written': [[SHOWN, { create: 'lost' }]],
  'the connection lost while it was posted': [[SHOWN, { publish: 'lost' }]],
  'the connection lost while the old one was cancelled': [
    [SHOWN, { publish: 'lost' }],
    [MOVED, { cancel: 'lost' }],
  ],
  'the connection lost while the old one was looked up': [
    [SHOWN, { publish: 'lost' }],
    [MOVED, { read: 'lost' }],
  ],
  'written, and the answer lost': [[SHOWN, { create: 'unheard' }]],
  'written, and cut off on the way back': [[SHOWN, { create: 'cut off' }]],
  'written, and not read back': [[SHOWN, { create: 'unread' }]],
  'written, and refused when it was read back': [[SHOWN, { create: 'hidden' }]],
  'written, and the page fell over the answer': [[SHOWN, { create: 'broken' }]],
  'posted, and the answer lost': [[SHOWN, { publish: 'unheard' }]],
  'the old one cancelled, and the answer lost': [
    [SHOWN, { publish: 'lost' }],
    [MOVED, { cancel: 'unheard' }],
  ],
  'the pin moved, and that failed too': [
    [SHOWN, { publish: 'lost' }],
    [MOVED, { publish: 'lost' }],
  ],
  'the words changed, and both not known to be written': [
    [SHOWN, { create: 'unheard' }],
    [REWORDED, { create: 'lost' }],
  ],
  'the words changed and put back, and the connection lost again': [
    [SHOWN, { publish: 'lost' }],
    [REWORDED, { create: 'unheard' }],
    [SHOWN, { create: 'lost' }],
  ],
};

for (const page of Object.keys(PAGES)) {
  for (const [name, taps] of Object.entries(FIRST)) {
    test(`${page}, ${name}: tapped again as it was, or with anything corrected`, async () => {
      for (const next of [SHOWN, ...CHANGED]) await assertPosted(page, [...taps, [next]]);
    });
  }

  test(`${page}, a custom service is given another name after a failed tap: it is posted with that one`, async () => {
    for (const wrong of [{ create: 'lost' }, { create: 'unheard' }, { publish: 'lost' }, { publish: 'unheard' }]) {
      await assertPosted(page, [[CUSTOM, wrong], [RENAMED]]);
      await assertPosted(page, [[CUSTOM, wrong], [RENAMED, wrong], [CUSTOM]]);
    }
  });

  test(`${page}, nothing changed and tapped again: the same errand, written once`, async () => {
    for (const wrong of [{ create: 'lost' }, { create: 'unheard' }, { publish: 'lost' }, { publish: 'unheard' }]) {
      const { server } = await play(page, 'at once', [[SHOWN, wrong], [SHOWN, wrong], [SHOWN]]);
      assert.equal(server.errands.length, 1, JSON.stringify(wrong));
    }
  });

  // The old one must not be written only to be cancelled: it would take a place under the limit, and with
  // a time it would post itself if the customer left then.
  test(`${page}, what never reached the server is not written after a correction`, async () => {
    for (const when of WHEN) {
      for (const next of CHANGED) {
        const { server, error } = await play(page, when, [
          [SHOWN, { create: 'lost' }],
          [SHOWN, { create: 'signed out' }],
          [next],
        ]);
        assert.ifError(error);
        assert.deepEqual(server.calls, ['create', 'publish']);
        assert.deepEqual(server.errands.map(({ input }) => input), [at(when, next).input]);
      }
    }
  });

  test(`${page}, the database cannot take it as it is: corrected, it is posted`, async () => {
    for (const next of [SHOWN, MOVED]) {
      await assertPosted(page, [[GARBLED], [GARBLED], [next]]);
      await assertPosted(page, [[GARBLED, { create: 'lost' }], [next]]);
      await assertPosted(page, [[GARBLED, { create: 'lost' }], [GARBLED], [next]]);
      await assertPosted(page, [[SHOWN, { publish: 'lost' }], [GARBLED], [next]]);
      await assertPosted(page, [[SHOWN, { create: 'unheard' }], [GARBLED], [next]]);
    }
  });

  test(`${page}, the identity check comes first: after it the same errand is posted`, async () => {
    for (const when of WHEN) {
      for (const next of [SHOWN, MOVED, REWORDED]) {
        const server = new Server();
        const errand = new PostedErrand(server);
        const tap = (screen) => PAGES[page](errand, at(when, screen), 'post');
        server.verified = false;
        for (let i = 0; i < 2; i += 1) await assert.rejects(tap(SHOWN), { code: 'ERR_VERIFICATION_REQUIRED' });
        server.verified = true;
        if (when === 'soon') server.sweep();
        assertOnlyThat({ server, shown: at(when, next), id: await tap(next) }, when);
        assert.equal(server.errands.length, next === SHOWN ? 1 : 2);
      }
    }
  });
}

const BUSINESS_FAILS = [
  { details: 'lost' },
  { details: 'unheard' },
  { details: 'ERR_ORG_ROLE_REQUIRED' },
  { publish: 'lost' },
  { publish: 'unheard' },
];

test('the form, first for a business and then personal: it is posted for no business', async () => {
  for (const wrong of [{ create: 'unheard' }, ...BUSINESS_FAILS]) {
    await assertPosted('the form', [[FOR_BUSINESS, wrong], [SHOWN]]);
  }
});

test('the form, first personal and then for a business: it is posted for that business', async () => {
  for (const wrong of [{ create: 'unheard' }, { publish: 'lost' }, { publish: 'unheard' }]) {
    await assertPosted('the form', [[SHOWN, wrong], [FOR_BUSINESS]]);
  }
});

test('the form, the person at the place taken off or their number corrected: that is what is posted', async () => {
  for (const next of [NOBODY_THERE, OTHER_PHONE]) {
    for (const wrong of BUSINESS_FAILS) {
      await assertPosted('the form', [[FOR_BUSINESS, wrong], [next]]);
      // And put back: the key of the first try must not bring back the first answer.
      await assertPosted('the form', [[FOR_BUSINESS, { publish: 'lost' }], [next, wrong], [FOR_BUSINESS]]);
    }
  }
});

test('the form, one button and then the other: still one errand', async () => {
  for (const first of [SHOWN, FOR_BUSINESS]) {
    for (const next of [first, MOVED]) {
      await assertPosted('the form', [[first, { create: 'unheard' }, 'write'], [next]]);
      await assertPosted('the form', [[first, { publish: 'lost' }], [next, {}, 'write']]);
    }
  }
  const { server } = await play('the form', 'at once', [[SHOWN, { publish: 'lost' }], [SHOWN, {}, 'write']]);
  assert.equal(server.errands.length, 1);

  const saved = new Server();
  const errand = new PostedErrand(saved);
  const id = await errand.write(SHOWN.input);
  assert.equal(await errand.post(SHOWN.input), id);
  assertOnlyThat({ server: saved, shown: SHOWN, id });
});

test('its time comes in the middle of the tap: it is posted once, for its business', async () => {
  await assertPosted('the card', [[SHOWN, { create: 'swept' }]]);
  await assertPosted('the form', [[SHOWN, { create: 'swept' }]]);
  await assertPosted('the form', [[FOR_BUSINESS, { create: 'swept' }]]);
  await assertPosted('the form', [[FOR_BUSINESS, { details: 'swept' }]]);
  // Twice in one tap, that tap gives up.
  const twice = [FOR_BUSINESS, { 0: 'swept', 4: 'swept' }];
  const { error } = await play('the form', 'later', [twice]);
  assert.equal(error?.code, 'ERR_ILLEGAL_TRANSITION');
  assertOnlyThat(await play('the form', 'later', [twice, [FOR_BUSINESS]]));
});

// It may be live with nobody knowing it here, so it is not given up for one that is not posted then.
test('the corrected errand is refused: the one before it stays, and is posted when that one is back', async () => {
  const refused = [
    [REWORDED, { create: 'ERR_RATE_LIMITED' }],
    [REWORDED, { create: 'lost' }],
    [{ ...REWORDED, business }, { details: 'ERR_ORG_ROLE_REQUIRED' }],
  ];
  for (const [next, wrong] of refused) {
    const { server, errand, first } = await afterFirst(SHOWN, { publish: 'unheard' });
    server.wrong = wrong;
    await assert.rejects(errand.post(next.input, next.business));
    assert.deepEqual(server.live, [first]);
    server.limit = server.errands.length;
    assertOnlyThat({ server, shown: SHOWN, id: await errand.post(SHOWN.input) });
    assert.equal(first.status, 'published');
  }
});

test('one place is left under the limit: a correction gets it, whatever became of the first try', async () => {
  for (const next of CHANGED) {
    const { server, errand } = await afterFirst(SHOWN, { create: 'lost' });
    server.limit = 1;
    assertOnlyThat({ server, shown: next, id: await errand.post(next.input) });
  }
});

test('posted, it is over: the next errand in the conversation is another one', async () => {
  const server = new Server();
  const errand = new PostedErrand(server);
  await errand.post(SHOWN.input);
  await errand.post(REWORDED.input);
  assert.deepEqual(server.open.map(({ status, input }) => [status, input]), [
    ['published', SHOWN.input],
    ['published', REWORDED.input],
  ]);
});

const statusAndWords = ({ status, input }) => [status, input.description];

// Nothing in a conversation says whether the next card corrects the errand or asks for another one, and
// a tap comes after a first one only when that one seemed to fail.
test('an errand a provider answered to stays when something else is posted', async () => {
  const taps = { 'the card': [[SHOWN, ANOTHER]], 'the form': [[SHOWN, ANOTHER], [FOR_BUSINESS, SHOWN]] };
  for (const [page, screens] of Object.entries(taps)) {
    for (const [first, next] of screens) {
      for (const status of ['offers_received', 'negotiating', 'agreed', 'payment_pending', 'in_progress', 'closed']) {
        for (const when of WHEN) {
          const server = new Server();
          const errand = new PostedErrand(server);
          server.wrong = { publish: 'unheard' };
          await assert.rejects(PAGES[page](errand, at(when, first), 'post'), { code: 'ERR_NETWORK' });
          server.errands[0].status = status;
          await PAGES[page](errand, at(when, next), 'post');
          assert.deepEqual(server.errands.map(statusAndWords), [
            [status, first.input.description],
            ['published', next.input.description],
          ]);
        }
      }
    }
  }
});

test('asked for again as it was, an errand with offers opens and is not written twice', async () => {
  const { server, errand, first } = await afterFirst(SHOWN, { publish: 'unheard' });
  first.status = 'offers_received';
  server.wrong = { publish: 'ERR_CONTENT_NOT_ALLOWED' };
  await assert.rejects(errand.post(REWORDED.input), { code: 'ERR_CONTENT_NOT_ALLOWED' });
  assert.equal(await errand.post(SHOWN.input), first.id);
  assert.deepEqual(server.open, [first]);
});

test('an errand that is replaced is cancelled for that reason, unless it went another way in that moment', async () => {
  for (const meanwhile of [undefined, 'cancelled', 'payment_pending']) {
    const { server, errand } = await afterFirst(SHOWN, { publish: 'unheard' });
    const look = server.getMyActiveJobs.bind(server);
    server.getMyActiveJobs = async () => {
      const seen = await look();
      if (meanwhile) server.errands[0].status = meanwhile;
      return seen;
    };
    await errand.post(MOVED.input);
    assert.deepEqual(
      server.errands.map(({ status, reason }) => [status, reason]),
      [meanwhile ? [meanwhile, undefined] : ['cancelled', 'replaced'], ['published', undefined]],
    );
  }
});

test('pressed twice in one moment it is one tap, and it ends as one', async () => {
  for (const button of ['write', 'post']) {
    for (const wrong of [{}, { create: 'lost' }, { create: 'unheard' }, { publish: 'unheard' }]) {
      const server = new Server();
      const errand = new PostedErrand(server);
      Object.assign(server, { wrong: { ...wrong } });
      const [first, second] = await Promise.allSettled([1, 2].map(() => errand[button](SHOWN.input, business)));
      assert.deepEqual(first, second);
      assert.equal(server.calls.filter((call) => call === 'create').length, 1);
      const id = first.value ?? (await errand[button](SHOWN.input, business));
      assertOnlyThat({ server, shown: FOR_BUSINESS, button, id }, JSON.stringify([button, wrong]));
    }
  }
});

// The pages keep other presses away while a tap is on its way. Should one come through, it may not post
// or cancel anything next to it.
test('another errand asked for while a tap is on its way changes nothing about that one', async () => {
  const server = new Server();
  const errand = new PostedErrand(server);
  const ids = await Promise.all([errand.post(SHOWN.input), errand.post(MOVED.input), errand.write(REWORDED.input)]);
  assert.deepEqual(ids, ['errand-1', 'errand-1', 'errand-1']);
  assertOnlyThat({ server, shown: SHOWN, id: 'errand-1' });
});

test('cancelled on another page or run out: the tap says so, and the next one writes it again', async () => {
  for (const wrong of ['lost', 'unheard']) {
    for (const status of ['cancelled', 'expired']) {
      const { server, errand, first } = await afterFirst(SHOWN, { publish: wrong });
      first.status = status;
      await assert.rejects(errand.post(SHOWN.input), { code: 'ERR_ILLEGAL_TRANSITION' });
      assertOnlyThat({ server, shown: SHOWN, id: await errand.post(SHOWN.input) });
    }
  }
});

test('cancelled on another page, "Save draft" saves it again and does not open the cancelled one', async () => {
  for (const wrong of ['lost', 'unheard']) {
    const { server, errand, first } = await afterFirst(SHOWN, { publish: wrong });
    first.status = 'cancelled';
    assertOnlyThat({ server, shown: SHOWN, button: 'write', id: await errand.write(SHOWN.input) });
  }
});

test('written with its answer lost, and cancelled on another page or run out: the next tap writes it again', async () => {
  for (const next of [SHOWN, MOVED, REWORDED]) {
    for (const button of ['write', 'post']) {
      for (const status of ['cancelled', 'expired']) {
        const { server, errand, first } = await afterFirst(SHOWN, { create: 'unheard' }, button);
        first.status = status;
        assertOnlyThat({ server, shown: next, button, id: await errand[button](next.input) });
      }
    }
  }
});

test('posted, done and closed before the next tap: that one opens it and posts no other', async () => {
  const { server, errand, first } = await afterFirst(SHOWN, { publish: 'unheard' });
  first.status = 'closed';
  assert.equal(await errand.post(SHOWN.input), first.id);
  assert.equal(server.errands.length, 1);
});

// The card looks at the errand's time for as long as this says no.
test('it is written once its id has come, and no longer when its cancel went out', async () => {
  const [shown, moved] = [SHOWN, MOVED].map((screen) => at('later', screen).input);
  const server = new Server();
  const errand = new PostedErrand(server);
  const after = async (input, wrong) => {
    server.wrong = wrong;
    await assert.rejects(errand.post(input));
    return [shown, moved].map((each) => errand.has(each));
  };
  assert.deepEqual(await after(shown, { create: 'unheard' }), [false, false]);
  assert.deepEqual(await after(shown, { publish: 'lost' }), [true, false]);
  assert.deepEqual(await after(moved, { cancel: 'lost' }), [false, false]);
  assert.deepEqual(await after(moved, { publish: 'lost' }), [false, true]);
});

test('a step that is tried again keeps its key, and a corrected errand has keys of its own', async () => {
  const server = new Server();
  const errand = new PostedErrand(server);
  const failing = async ({ input }, kind) => {
    server.wrong = { [kind]: 'lost' };
    await assert.rejects(errand.post(input, business), { code: 'ERR_NETWORK' });
  };
  for (const kind of ['create', 'details', 'publish']) for (let i = 0; i < 2; i += 1) await failing(SHOWN, kind);
  for (const kind of ['create', 'cancel', 'publish']) for (let i = 0; i < 2; i += 1) await failing(REWORDED, kind);
  await errand.post(REWORDED.input, business);

  assert.deepEqual(server.errands.map(({ status }) => status), ['cancelled', 'published']);
  const { read, ...keys } = server.keys;
  assert.equal(read.length, 3, 'the open errands are read only while one is to be cancelled');
  const used = Object.fromEntries(Object.entries(keys).map(([kind, sent]) => [kind, new Set(sent).size]));
  assert.deepEqual(used, { create: 2, details: 2, publish: 2, cancel: 1 });
  assert.equal(new Set(Object.values(keys).flat()).size, 7);
  assert.equal(keys.details.length, 4, 'details the server has are not sent again');
});

// Two things go wrong one after the other, at any call and in every way, and then a tap goes through.
test('whatever went wrong twice, the tap that goes through leaves that one errand', async () => {
  const ways = {
    create: ['lost', 'unheard', 'swept', 'signed out', 'hidden', 'ERR_INVALID_ARGUMENT'],
    details: ['lost', 'unheard', 'swept', 'ERR_ORG_ROLE_REQUIRED'],
    publish: ['lost', 'unheard', 'ERR_VERIFICATION_REQUIRED'],
    cancel: ['lost', 'unheard', 'signed out'],
    read: ['lost'],
  };
  let ends = 0;
  const from = async (when, taps, more) => {
    if (more > 0) await from(when, [...taps, [GARBLED]], more - 1);
    for (const screen of [SHOWN, MOVED, FOR_BUSINESS]) {
      const through = await play('the form', when, [...taps, [screen]]);
      assertOnlyThat(through);
      ends += 1;
      if (more === 0) continue;
      for (const [nth, call] of through.server.calls.entries()) {
        for (const how of ways[call]) {
          const next = [...taps, [screen, { [nth]: how }]];
          const played = await play('the form', when, next);
          if (played.error) await from(when, next, more - 1);
          else assertOnlyThat(played);
        }
      }
    }
  };
  for (const when of ['at once', 'soon']) await from(when, [], 2);
  assert.ok(ends > 4000, `${ends} ways`);
});

/** A point as the database gives it out: its bytes in hex, with the system it is in. */
function pointAsHex(longitude, latitude) {
  const bytes = new DataView(new ArrayBuffer(25));
  bytes.setUint8(0, 1);
  bytes.setUint32(1, 0x20000001, true);
  bytes.setUint32(5, 4326, true);
  bytes.setFloat64(9, longitude, true);
  bytes.setFloat64(17, latitude, true);
  return Buffer.from(bytes.buffer).toString('hex').toUpperCase();
}

// Were anything lost between what is sent and the row that comes back, a corrected errand would be taken
// for the one before it, cancelled and written a second time.
test('a corrected errand is known again in the row the server answers with', async () => {
  const input = {
    ...custom,
    pickup: { label: 'The market', point: { latitude: 6.123456789012345, longitude: 3.1 }, landmarkNote: 'Blue gate' },
    destination: { label: 'The station', point: { latitude: -1.9, longitude: 30.000000000000004 } },
    scheduledAt: new Date('2027-01-05T09:00:00Z'),
    preferredPrice: { amountMinor: 150000, currency: 'NGN' },
    itemFloat: { amountMinor: 200000, currency: 'NGN' },
    mediaPaths: ['me/front.jpg', 'me/back.jpg'],
  };
  const sent = [];
  const gateway = new SupabaseGateway({});
  gateway.rpc = async (name, args) => {
    sent.push([name, args]);
    if (sent.length === 1) fail('ERR_NETWORK');
    return 'request-1';
  };
  gateway.selectSingle = async () => {
    const [, p] = sent.findLast(([name]) => name === 'create_request');
    return {
      id: 'request-1',
      customer_id: 'me',
      service_categories: { key: p.p_category_key },
      is_custom_category: p.p_is_custom_category,
      custom_category_label: p.p_custom_category_label,
      description: p.p_description,
      urgency: p.p_urgency,
      status: sent.at(-1)[0] === 'publish_request' ? 'published' : 'draft',
      pickup_label: p.p_pickup_label,
      pickup_point: pointAsHex(p.p_pickup_lng, p.p_pickup_lat),
      pickup_landmark_note: p.p_pickup_landmark_note,
      destination_label: p.p_destination_label,
      destination_point: pointAsHex(p.p_destination_lng, p.p_destination_lat),
      destination_landmark_note: null,
      scheduled_at: '2027-01-05T09:00:00+00:00',
      preferred_price_minor: p.p_preferred_price_minor,
      item_float_minor: p.p_item_float_minor,
      declared_value_minor: null,
      currency: 'NGN',
      created_at: '2026-12-31T09:00:00+00:00',
    };
  };
  gateway.selectList = async () => [{ storage_path: 'me/back.jpg' }, { storage_path: 'me/front.jpg' }];

  const errand = new PostedErrand(new SupabaseRequestRepository(gateway));
  const before = { ...input, pickup: { ...input.pickup, point: { latitude: 6.1, longitude: 3.1 } } };
  await assert.rejects(errand.post(before), { code: 'ERR_NETWORK' });
  await errand.post(input);
  assert.deepEqual(sent.map(([name]) => name), ['create_request', 'create_request', 'publish_request']);
});

// Which fields it compares for a key is the server's own affair, and may change.
test('a corrected errand is told from the one before it by every field, also when the server compares none', async () => {
  const money = (amountMinor) => ({ amountMinor, currency: 'NGN' });
  const first = {
    ...parcel,
    scheduledAt: new Date('2027-01-05T09:00:00Z'),
    preferredPrice: money(1),
    itemFloat: money(1),
    declaredValue: money(1),
    mediaPaths: ['me/front.jpg'],
  };
  const corrections = {
    categoryId: 'repairs',
    isCustomCategory: true,
    description: 'Collect two parcels',
    pickup: NOTED.input.pickup,
    destination: REROUTED.input.destination,
    urgency: 'urgent',
    scheduledAt: new Date('2027-01-05T10:00:00Z'),
    preferredPrice: money(2),
    itemFloat: money(2),
    declaredValue: money(2),
    mediaPaths: ['me/front.jpg', 'me/back.jpg'],
  };
  for (const [field, value] of Object.entries(corrections)) {
    const server = new Server();
    server.once = (key, asked, run) => Server.prototype.once.call(server, key, 'the same for all', run);
    const errand = new PostedErrand(server);
    server.wrong = { create: 'unheard' };
    await assert.rejects(errand.post(first));
    const input = { ...first, [field]: value };
    assertOnlyThat({ server, shown: { input }, id: await errand.post(input) }, field);
  }
});

// No refusal comes before the key is looked at today. Were there one, the errand it hides would hold the
// key, and the next one would be sent with that key again and again.
test('refused before its key was looked at: the corrected errand gets a key of its own', async () => {
  const { server, errand } = await afterFirst(SHOWN, { create: 'unheard' });
  const create = server.createRequest;
  server.createRequest = async () => fail('ERR_FEATURE_UNAVAILABLE');
  await assert.rejects(errand.post(SHOWN.input), { code: 'ERR_FEATURE_UNAVAILABLE' });
  server.createRequest = create;
  assert.equal(await errand.post(REWORDED.input), 'errand-2');
});

// The browser tests post to a stand-in server. Where it refuses in another way than the real one, the
// class goes another way there, and those tests say nothing about it.
test('on the stand-in server of the browser tests: corrected, posted and cancelled as on the real one', async () => {
  mockBehavior.latencyMs = 2;
  const requests = new MockRequestRepository(createMockDatabase(), mockBehavior);
  const errand = new PostedErrand(requests);
  const before = await requests.getMyActiveJobs();
  const answerLost = async ({ input }) => {
    mockBehavior.answersLost = true;
    await assert.rejects(errand.post(input), { code: 'ERR_NETWORK' });
    mockBehavior.answersLost = false;
  };

  await answerLost(SHOWN);
  await answerLost(MOVED);
  const corrected = await errand.post(REWORDED.input);

  // Posted on its own page meanwhile, and then one that is cancelled there.
  const posted = await errand.write(parcel);
  await requests.publishRequest(posted, 'the key of its own page');
  assert.equal(await errand.post(parcel), posted);

  const cancelled = await errand.write(parcel);
  await requests.cancelRequest(cancelled, 'changed_mind', 'another key of its own page');
  await assert.rejects(errand.post(parcel), { code: 'ERR_ILLEGAL_TRANSITION' });

  // Posted, the answer lost, and cancelled then.
  const unheard = await errand.write(parcel);
  await answerLost(SHOWN);
  await requests.cancelRequest(unheard, 'changed_mind', 'a third key of its own page');
  await assert.rejects(errand.post(parcel), { code: 'ERR_ILLEGAL_TRANSITION' });

  const again = await errand.post(parcel);
  const open = (await requests.getMyActiveJobs()).filter(({ id }) => !before.some((job) => job.id === id));
  assert.deepEqual(
    open.map(({ id, status }) => [id, status]).sort(),
    [corrected, posted, again].map((id) => [id, 'published']).sort(),
  );

  for (const call of [
    requests.publishRequest('nobody knows it', 'a key for nothing'),
    requests.cancelRequest('nobody knows it', 'replaced', 'another key for nothing'),
  ]) {
    await assert.rejects(call, { code: 'ERR_REQUEST_NOT_FOUND' });
  }
});

// These tests cannot open a page, so they read it. A card comes and goes with its message, and an
// errand that went with it would leave its draft behind.
const PAGE_HOLDS = {
  'concierge/ConciergeClient.tsx': 1,
  'concierge/PublishCard.tsx': 0,
  'requests/new/NewRequestClient.tsx': 1,
};

const pageSource = (file) =>
  readFileSync(new URL(`../src/app/[locale]/(app)/${file}`, import.meta.url), 'utf8').replaceAll('\r\n', '\n');

test('the pages write an errand in no other way, and hold one for as long as they are open', () => {
  for (const [file, held] of Object.entries(PAGE_HOLDS)) {
    const page = pageSource(file);
    assert.equal(page.split('useState(() => new PostedErrand(requestRepository))').length - 1, held, file);
    assert.doesNotMatch(page, /\.(createRequest|setRequestBusinessDetails)\(/, file);
  }
});

// The next card may come while the last one's tap is on its way, and that tap would then end after the
// newer one: the page went to the older errand, or both were posted.
test('while a tap of the conversation is on its way, no card has a button that works', () => {
  assert.match(pageSource('concierge/ConciergeClient.tsx'), /const \[posting, setPosting\] = useState\(false\);/);
  const card = pageSource('concierge/PublishCard.tsx');
  assert.match(card, /if \(posting\) return;/);
  assert.match(card, /disabled=\{\(posting && publishedId === null\) \|\| /);
  assert.match(card, /onPosting\(true\);[^]*await errand\.post\([^]*catch \(e\) \{[^]*onPosting\(false\);/);
});

test('while a tap is on its way nothing it sent can be changed on the screen', () => {
  assert.match(pageSource('concierge/PublishCard.tsx'), /<div [^>]*inert=\{posting\}>\s*<PickupMap\b/);
  const page = pageSource('requests/new/NewRequestClient.tsx');
  const [form] = page.match(/<form\b[^]*<\/form>/);
  assert.match(form, /^<form\s+id="new-request"\s+inert=\{busy\}/);
  assert.doesNotMatch(page.replace(form, ''), /<(PickupMap|MoneyField|input|textarea|select)\b/, 'a field outside the form');
  // Outside, a screen reader still finds the buttons and what the page says.
  assert.match(page.replace(form, ''), /type="submit"\s+form="new-request"/);
});

test('an errand that is personal again is sent with no business, not without a word about it', async () => {
  const sent = [];
  const gateway = new SupabaseGateway({
    rpc: async (name, params) => {
      sent.push([name, params]);
      return { data: null, error: null };
    },
  });
  const requests = new SupabaseRequestRepository(gateway);
  await requests.setRequestBusinessDetails({ requestId: 'request-1', organizationId: null }, 'key-1');
  await requests.setRequestBusinessDetails(
    { requestId: 'request-1', organizationId: 'org-1', poReference: ' ', costCenter: 'Stores' },
    'key-2',
  );
  const name = 'set_request_business_details';
  // The function has no default for the business: left out, the call would find no function at all.
  assert.deepEqual(sent, [
    [name, { p_idempotency_key: 'key-1', p_request_id: 'request-1', p_organization_id: null }],
    [
      name,
      {
        p_idempotency_key: 'key-2',
        p_request_id: 'request-1',
        p_organization_id: 'org-1',
        p_cost_center: 'Stores',
      },
    ],
  ]);
});
