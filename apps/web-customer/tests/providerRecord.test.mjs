// What a customer compares providers by: only what there is.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const { offerFromRow, rankedOfferFromRow } = await import('../src/lib/supabase/mappers.ts');
const { providerInsightsFromRow } = await import('../src/lib/supabase/providerToolsRepository.ts');
const { providerRecord } = await import('../src/lib/providerRecord.ts');

const row = {
  id: 'offer-1',
  thread_id: 'thread-1',
  request_id: 'request-1',
  provider_id: 'provider-1',
  author_side: 'provider',
  amount_minor: 450000,
  currency: 'NGN',
  message: null,
  status: 'pending',
  round: 1,
  expires_at: null,
  created_at: '2026-12-22T10:00:00Z',
};
/** As `get_provider_card` answers for somebody who was approved this morning. */
const newcomer = {
  display_name: 'Ngozi',
  business_name: null,
  trust_level: 'new',
  rating_avg_milli: 0,
  rating_count: 0,
  jobs_completed: 0,
};
const record = (card, rank) => providerRecord(en, offerFromRow(row, card), rank);

// 2026-12-22: every provider began as "★ 0.00 · 0 ratings · new".
test('somebody without jobs is new on Suskii, with no stars', () => {
  assert.equal(record(newcomer), 'New on Suskii, no jobs yet');
  const rank = rankedOfferFromRow({
    offer_id: 'offer-1',
    provider_id: 'provider-1',
    display_name: 'Ngozi',
    amount_minor: 450000,
    currency: 'NGN',
    score: '0.8',
    rating_avg_milli: 0,
    rating_count: 0,
    completion_rate_bps: 10000,
    factors: { cheapest: true, offers_compared: 1, new_provider: true },
    distance_km: null,
  });
  assert.equal(record(newcomer, rank), 'New on Suskii, no jobs yet');
});

test('jobs are counted before anybody has left a rating', () => {
  assert.equal(record({ ...newcomer, jobs_completed: 1 }), '1 job done');
  assert.equal(record({ ...newcomer, jobs_completed: 12 }), '12 jobs done');
});

test('ratings, jobs and a level above the first one read as words', () => {
  assert.equal(
    record({ ...newcomer, trust_level: 'trusted', rating_avg_milli: 4730, rating_count: 9, jobs_completed: 12 }),
    'Trusted · ★ 4.7 · 9 ratings · 12 jobs done',
  );
  assert.equal(
    record({ ...newcomer, rating_avg_milli: 5000, rating_count: 1, jobs_completed: 3 }),
    '★ 5.0 · 1 rating · 3 jobs done',
  );
});

// "Award the Verified badge only after successful verification" (owner, 2026-12-30).
test('the badge is there for a clear yes of the server and for nothing else', () => {
  const badge = (card) => offerFromRow(row, card).providerVerified;
  assert.equal(badge({ ...newcomer, verified: true }), true);
  for (const said of [false, null, undefined, 'true', 1, 'yes']) assert.equal(badge({ ...newcomer, verified: said }), false, String(said));
  assert.equal(badge(null), false);
  // A level is no badge, and the word does not stand there twice.
  assert.equal(badge({ ...newcomer, trust_level: 'verified' }), false);
  const experienced = { ...newcomer, trust_level: 'verified', jobs_completed: 3 };
  assert.equal(record(experienced), 'Verified · 3 jobs done');
  assert.equal(record({ ...experienced, verified: true }), '3 jobs done');
  assert.equal(record({ ...experienced, trust_level: 'elite', verified: true }), 'Elite · 3 jobs done');
});

test('a card that could not be read claims nothing, not even that somebody is new', () => {
  assert.equal(record(null), '');
  assert.equal(offerFromRow(row, null).providerJobsCompleted, undefined);
});

test('a provider reads whether there are ratings behind their own numbers', () => {
  const answer = {
    acceptance_rate: '0.5000',
    completion_rate: '1.0000',
    avg_rating: '0.00',
    five_star_share: '0',
    avg_response_time_seconds: 0,
    period_days: 30,
    rating_count: 0,
  };
  assert.equal(providerInsightsFromRow(answer).ratingCount, 0);
  assert.equal(providerInsightsFromRow({ ...answer, rating_count: 7 }).ratingCount, 7);
});
