// An errand's chat as staff read it, and the ticket that opens it. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { mapChatMessage } from '../src/lib/supabase/chatMappers.ts';

const row = (over) => ({
  id: 'm1',
  sender_id: 'customer',
  type: 'text',
  body: 'Where are you?',
  media_path: null,
  moderation_status: 'approved',
  created_at: '2026-12-22T10:00:00Z',
  ...over,
});
const names = new Map([
  ['customer', 'Ada'],
  ['worker', 'Tayo'],
]);
const read = (over, urls = new Map()) => mapChatMessage(row(over), 'customer', names, urls);

test('whoever is not the customer is on the provider side, a worker included', () => {
  assert.deepEqual([read({}).from, read({}).name], ['customer', 'Ada']);
  assert.deepEqual([read({ sender_id: 'worker' }).from, read({ sender_id: 'worker' }).name], ['provider', 'Tayo']);
  // A profile that is gone, or in a country this person does not cover.
  assert.equal(read({ sender_id: 'gone' }).name, undefined);
});

test("the server's own line is nobody's, though it carries the caller's id", () => {
  const line = read({ type: 'system', body: null });
  assert.deepEqual([line.from, line.name, line.text], ['system', undefined, undefined]);
  assert.ok(dict.jobs.chat.kinds.system);
});

test('a picture shows when it could be signed, and says so when it could not', () => {
  const urls = new Map([['a.jpg', 'https://files.test/a.jpg'], ['b.jpg', null]]);
  assert.equal(read({ type: 'image', body: null, media_path: 'a.jpg' }, urls).url, 'https://files.test/a.jpg');
  const unsigned = read({ type: 'image', body: '', media_path: 'b.jpg' }, urls);
  assert.deepEqual([unsigned.url, unsigned.text], [undefined, undefined]);
  for (const kind of ['image', 'voice_note', 'location', 'offer_card']) assert.ok(dict.jobs.chat.kinds[kind], kind);
});

test('a message the other person never got is marked', () => {
  assert.equal(read({}).withheld, false);
  assert.equal(read({ moderation_status: 'rejected' }).withheld, true);
});
