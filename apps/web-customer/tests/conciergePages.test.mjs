// Ask Suskii on the website: it asks as the app does (`client_actions: 3`), so a question about
// Suskii is answered from the checked facts, and every page the server may name opens one that is
// here. Before 2026-12-23 it sent 2, and "how much is the service charge?" was answered "Suskii does
// not charge a service fee".
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { test } from 'node:test';

import './support/site.mjs';

const { PAGES } = await import('../../../supabase/functions/concierge/knowledge.ts');
const { CONCIERGE_PAGE_KEYS, conciergePage } = await import('../src/lib/conciergePages.ts');
const { conciergeMessageFromRow } = await import('../src/lib/supabase/mappers.ts');
const { SupabaseConciergeRepository } = await import('../src/lib/supabase/unavailableRepositories.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

const row = (over) => ({
  id: 'message-1',
  conversation_id: 'conversation-1',
  role: 'assistant',
  body: 'Tap to open it.',
  structured_draft: null,
  proposed_action: 'none',
  action_target: null,
  created_at: '2026-12-23T11:40:00Z',
  ...over,
});

test('every page the server may name has a card here, and no other', () => {
  assert.deepEqual([...CONCIERGE_PAGE_KEYS].sort(), PAGES.map((page) => page.key).sort());
});

test('every card goes to a page of this website and says what it is called', () => {
  for (const key of CONCIERGE_PAGE_KEYS) {
    const page = conciergePage(key);
    const file = new URL(`../src/app/[locale]/(app)${page.path}/page.tsx`, import.meta.url);
    assert.ok(existsSync(file), `${key} -> ${page.path}`);
    assert.ok(page.title(en), key);
  }
  assert.equal(conciergePage('admin'), undefined);
  assert.equal(conciergePage(undefined), undefined);
});

test('a card opens the page that has what it names, not the one that says "get the app"', () => {
  const path = (key) => conciergePage(key).path;
  for (const key of ['meet_account', 'meet_settings', 'meet_privacy', 'meet_blocked']) {
    assert.equal(path(key), '/meet/account', key);
  }
  assert.equal(path('meet_notifications'), '/settings');
  assert.equal(path('meet_event_new'), '/meet/events');
  for (const key of ['meet_chats', 'meet_explore', 'meet_photos', 'meet_verify']) {
    assert.equal(path(key), '/meet', key);
  }
});

test('open_page:<key> is read with its key; anything else opens nothing', () => {
  const wallet = conciergeMessageFromRow(row({ proposed_action: 'open_page:wallet' }));
  assert.equal(wallet.proposedAction, 'open_page');
  assert.equal(wallet.actionTarget, 'wallet');
  for (const action of ['open_page:', 'open_page:../admin', 'open_page:Wallet', 'open_pages', null]) {
    const message = conciergeMessageFromRow(row({ proposed_action: action }));
    assert.equal(message.proposedAction, 'none', String(action));
    assert.equal(message.actionTarget, undefined);
  }
  const request = conciergeMessageFromRow(row({ proposed_action: 'open_request', action_target: 'request-1' }));
  assert.equal(request.proposedAction, 'open_request');
  assert.equal(request.actionTarget, 'request-1');
});

test('a message asks for the answers from the checked facts', async () => {
  const sent = [];
  const site = new SupabaseConciergeRepository({
    invokeFunction: async (name, body) => {
      sent.push([name, body]);
      return { reply: 'Suskii currently charges a 5% service charge.' };
    },
  });
  const chunks = [];
  for await (const chunk of site.sendMessage('conversation-1', 'How much is the service charge?', 'key-1')) {
    chunks.push(chunk);
  }
  assert.deepEqual(chunks, ['Suskii currently charges a 5% service charge.']);
  assert.deepEqual(sent, [
    [
      'concierge',
      {
        conversation_id: 'conversation-1',
        text: 'How much is the service charge?',
        idempotency_key: 'key-1',
        client_actions: 3,
      },
    ],
  ]);
});
