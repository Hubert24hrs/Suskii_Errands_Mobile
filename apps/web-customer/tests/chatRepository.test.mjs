// The website's chat on Supabase. The gateway is the real one, so the timer, the job's channel and
// what the page sends itself all run; only its reads, its calls and its channel are stand-ins.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseChatRepository } = await import('../src/lib/supabase/chatRepository.ts');

/** A job whose conversation row appears with its first message, as `send_message` writes it. */
function jobChat() {
  const chat = { rows: [], lookups: 0, failLookups: 0, listeners: new Set() };
  chat.write = (sender, body) => {
    const id = chat.rows.length + 1;
    chat.rows.push({
      id,
      conversation_id: 'conversation-1',
      sender_id: sender,
      type: 'text',
      body,
      created_at: `2026-12-22T09:00:0${id}Z`,
    });
    return id;
  };
  const gateway = new SupabaseGateway({ auth: { getSession: async () => ({ data: { session: null } }) } });
  gateway.selectSingle = async (table) => {
    assert.equal(table, 'conversations');
    chat.lookups += 1;
    if (chat.failLookups > 0) {
      chat.failLookups -= 1;
      throw new Error('the lookup failed');
    }
    return chat.rows.length === 0 ? null : { id: 'conversation-1' };
  };
  gateway.selectList = async (table, _columns, options) => {
    if (table === 'message_reads') return [];
    return options.column === 'id'
      ? chat.rows.filter((row) => String(row.id) === options.value)
      : chat.rows.map((row) => ({ ...row }));
  };
  gateway.rpc = async (name, args) => {
    assert.equal(name, 'send_message');
    return chat.write('user-1', args.p_body);
  };
  gateway.listen = (topic, listener) => {
    assert.equal(topic, 'job:job-1');
    chat.listeners.add(listener);
    return () => chat.listeners.delete(listener);
  };
  chat.repository = new SupabaseChatRepository(gateway);
  return chat;
}

const settle = () => new Promise((resolve) => setImmediate(resolve));
const send = (chat, text) =>
  chat.repository.sendMessage({ jobId: 'job-1', type: 'text', idempotencyKey: 'key-1', text });

/** Opens the chat and collects the text of every list the page is given. */
async function open(chat, options) {
  const seen = [];
  const leave = chat.repository.watchMessages('job-1', (messages) => seen.push(messages.map((m) => m.text)), options);
  await settle();
  return { seen, leave };
}

// C4 (2026-12-22): the box emptied and the chat stayed empty until the page was loaded again.
test('the first message of an empty chat shows as soon as it is sent', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const chat = jobChat();
  const { seen, leave } = await open(chat);
  assert.deepEqual(seen, [[]]);
  await send(chat, 'Which gate will you use?');
  await settle();
  assert.deepEqual(seen, [[], ['Which gate will you use?']]);
  leave();
});

test('the other person writing first shows on the open page, broadcast or not', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const chat = jobChat();
  const { seen, leave } = await open(chat);
  chat.write('provider-1', 'Leaving now.');
  for (const listener of chat.listeners) listener.onMessage();
  await settle();
  assert.deepEqual(seen.at(-1), ['Leaving now.']);
  // No broadcast this time: the timer finds it.
  chat.write('provider-1', 'Two minutes away.');
  t.mock.timers.tick(10_000);
  await settle();
  assert.deepEqual(seen.at(-1), ['Leaving now.', 'Two minutes away.']);
  leave();
});

test('a first look that fails is made again', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const chat = jobChat();
  chat.write('provider-1', 'Leaving now.');
  chat.failLookups = 1;
  const { seen, leave } = await open(chat);
  assert.deepEqual(seen, []);
  t.mock.timers.tick(10_000);
  await settle();
  assert.deepEqual(seen, [['Leaving now.']]);
  leave();
});

test('an empty chat is told once, and closing it stops the looking', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const chat = jobChat();
  const { seen, leave } = await open(chat);
  t.mock.timers.tick(10_000);
  await settle();
  assert.deepEqual([seen, chat.lookups], [[[]], 2]);
  leave();
  t.mock.timers.tick(60_000);
  await settle();
  await send(chat, 'Anybody there?');
  await settle();
  assert.deepEqual([seen, chat.lookups, chat.listeners.size], [[[]], 2, 0]);
});

test('a job whose chat can no longer begin is looked up once', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const chat = jobChat();
  const { seen } = await open(chat, { mayBegin: false });
  t.mock.timers.tick(60_000);
  await settle();
  assert.deepEqual([seen, chat.lookups, chat.listeners.size], [[[]], 1, 0]);
});
