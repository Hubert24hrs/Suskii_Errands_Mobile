// The website's live lists on Supabase: what a look at the server that half failed leaves on the
// page, and what the next look puts right. The gateway and its timer are the real ones; its reads
// and calls are stand-ins.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseGateway } = await import('../src/lib/supabase/gateway.ts');
const { SupabaseOfferRepository } = await import('../src/lib/supabase/offerRepository.ts');
const { SupabaseSupportRepository } = await import('../src/lib/supabase/supportRepository.ts');
const { SupabaseDisputeRepository } = await import('../src/lib/supabase/disputeRepository.ts');

/** `tables` is the server's rows, read afresh each time; only the columns asked for come back. */
function site({ tables, rpc }) {
  const gateway = new SupabaseGateway({ auth: { getSession: async () => ({ data: { session: null } }) } });
  gateway.selectList = async (table, columns) => {
    const wanted = columns.split(',').map((column) => column.trim());
    return tables[table].map((row) =>
      Object.fromEntries(wanted.filter((column) => column in row).map((column) => [column, row[column]])),
    );
  };
  gateway.rpc = rpc;
  gateway.listen = () => () => {};
  gateway.currentAuthUserId = async () => 'user-1';
  return gateway;
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

const offerRow = {
  id: 'offer-1',
  thread_id: 'thread-1',
  request_id: 'request-1',
  provider_id: 'provider-1',
  author_side: 'provider',
  amount_minor: 650000,
  currency: 'NGN',
  status: 'pending',
  round: 1,
  expires_at: '2026-12-22T09:30:00Z',
  created_at: '2026-12-22T09:00:00Z',
};
const card = { provider_id: 'provider-1', display_name: 'Musa Bello', rating_avg_milli: 4800, trust_level: 'trusted' };

// C20 (2026-12-22): one failed look at the provider's card left the offers on "loading" for good.
test('an offer shows before its provider has a name, and gets the name at the next look', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  let failures = 1;
  let lookups = 0;
  const gateway = site({
    tables: { offers: [offerRow] },
    rpc: async (name) => {
      assert.equal(name, 'get_provider_card');
      lookups += 1;
      if (failures > 0) {
        failures -= 1;
        throw new Error('the lookup failed');
      }
      return [card];
    },
  });
  const seen = [];
  const leave = new SupabaseOfferRepository(gateway).watchOffers('request-1', (offers) =>
    seen.push(offers.map((o) => [o.amount.amountMinor, o.providerName])),
  );
  await settle();
  assert.deepEqual(seen, [[[650000, '']]]);
  t.mock.timers.tick(10_000);
  await settle();
  assert.deepEqual(seen.at(-1), [[650000, 'Musa Bello']]);
  // A card that came is kept.
  t.mock.timers.tick(10_000);
  await settle();
  assert.equal(lookups, 2);
  leave();
});

test('an accepted offer is accepted, whether or not its provider can be looked up', async () => {
  const gateway = site({
    tables: { offers: [offerRow] },
    rpc: async (name) => {
      if (name === 'get_provider_card') throw new Error('the lookup failed');
      assert.equal(name, 'accept_offer');
      return 'request-1';
    },
  });
  gateway.selectSingle = async () => ({ ...offerRow, status: 'accepted' });
  const offer = await new SupabaseOfferRepository(gateway).acceptOffer('offer-1', 'key-1');
  assert.deepEqual([offer.status, offer.providerName], ['accepted', '']);
});

// B16 (2026-12-22): the second of two replies in a row changes nothing about the ticket but its
// updated_at, which was not asked for.
test('a second reply in a row shows, and one that could not be read is asked for again', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const reply = (id, body) => ({
    id,
    ticket_id: 'ticket-1',
    author_id: 'staff-1',
    body,
    created_at: `2026-12-22T09:0${id}:00Z`,
  });
  const tables = {
    support_tickets: [
      {
        id: 'ticket-1',
        request_id: null,
        category: 'Where is my refund?',
        status: 'waiting_on_user',
        created_at: '2026-12-22T08:00:00Z',
        updated_at: '2026-12-22T09:01:00Z',
      },
    ],
    ticket_messages: [reply(1, 'We are looking into it.')],
  };
  const gateway = site({ tables, rpc: async () => assert.fail('nothing is called') });
  const seen = [];
  const leave = new SupabaseSupportRepository(gateway).watchTickets((tickets) =>
    seen.push(tickets[0].messages.map((m) => m.body)),
  );
  await settle();
  assert.deepEqual(seen, [['We are looking into it.']]);

  const selectList = gateway.selectList;
  gateway.selectList = async (table, columns) => {
    if (table === 'ticket_messages') throw new Error('the messages did not come');
    return selectList(table, columns);
  };
  tables.ticket_messages.push(reply(2, 'It is on its way.'));
  tables.support_tickets[0].updated_at = '2026-12-22T09:02:00Z';
  t.mock.timers.tick(30_000);
  await settle();
  assert.equal(seen.length, 1);
  gateway.selectList = selectList;
  t.mock.timers.tick(30_000);
  await settle();
  assert.deepEqual(seen.at(-1), ['We are looking into it.', 'It is on its way.']);
  leave();
});

test('a dispute whose details did not come is asked for again', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  let failures = 1;
  const gateway = site({
    tables: {
      disputes: [
        { id: 'dispute-1', created_at: '2026-12-22T09:00:00Z', status: 'open', updated_at: '2026-12-22T09:00:00Z' },
      ],
    },
    rpc: async (name) => {
      assert.equal(name, 'get_my_dispute');
      if (failures > 0) {
        failures -= 1;
        throw new Error('the details did not come');
      }
      return {
        id: 'dispute-1',
        request_id: 'request-1',
        reason_code: 'not_as_described',
        status: 'open',
        created_at: '2026-12-22T09:00:00Z',
        my_role: 'customer',
      };
    },
  });
  const seen = [];
  const leave = new SupabaseDisputeRepository(gateway).watchDispute('request-1', (dispute) =>
    seen.push(dispute?.id),
  );
  await settle();
  assert.deepEqual(seen, []);
  t.mock.timers.tick(15_000);
  await settle();
  assert.deepEqual(seen, ['dispute-1']);
  leave();
});
