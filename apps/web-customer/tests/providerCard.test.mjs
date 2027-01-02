// How long the site goes by what it read about a provider (src/lib/supabase/offerRepository.ts). "Verified"
// has to go away soon after staff took an approval back, and the offers stay when a card cannot be read.
// Mirrors packages/suskii_data/test/supabase_provider_card_test.dart.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import './support/site.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { SupabaseOfferRepository } = await import('../src/lib/supabase/offerRepository.ts');

const ROW = {
  id: 'offer-1',
  request_id: 'req-1',
  provider_id: 'provider-1',
  amount_minor: 250000,
  currency: 'NGN',
  status: 'pending',
  round: 1,
  created_at: '2026-12-31T10:00:00Z',
};

let server;
let offers;
beforeEach(() => {
  server = { verified: true, offline: false, reads: 0 };
  offers = new SupabaseOfferRepository({
    watchRows: (_table, _columns, onChange) => (void onChange([ROW]), () => {}),
    rpc: async (fn, args) => {
      assert.deepEqual([fn, args], ['get_provider_card', { p_provider_id: 'provider-1' }]);
      server.reads += 1;
      if (server.offline) throw new AppError('ERR_NETWORK');
      return [{ display_name: 'Musa', trust_level: 'new', verified: server.verified }];
    },
  });
});

const read = () => new Promise((resolve) => offers.watchOffers('req-1', ([offer]) => resolve(offer)));

test('the badge goes a few minutes after an approval was taken back', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.UTC(2026, 11, 31, 10) });
  assert.equal((await read()).providerVerified, true);
  server.verified = false;
  // The list is read every ten seconds, the card is not.
  t.mock.timers.tick(50_000);
  assert.equal((await read()).providerVerified, true);
  assert.equal(server.reads, 1);
  t.mock.timers.tick(120_000);
  assert.equal((await read()).providerVerified, false);
  assert.equal(server.reads, 2);
});

test('a card that cannot be read again stands until it can, and is asked for each time', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.UTC(2026, 11, 31, 10) });
  await read();
  Object.assign(server, { offline: true, verified: false });
  t.mock.timers.tick(180_000);
  const kept = await read();
  assert.deepEqual([kept.providerName, kept.providerVerified], ['Musa', true]);
  server.offline = false;
  t.mock.timers.tick(10_000);
  assert.equal((await read()).providerVerified, false);
});

test('without any card the offer stands there without a name and without a badge', async () => {
  server.offline = true;
  const offer = await read();
  assert.deepEqual([offer.providerName, offer.providerVerified, offer.amount.amountMinor], ['', false, 250000]);
});
