// Whose errand it is (C10, 2026-12-22): the server also shows somebody the jobs they do for other
// people, and the list of their own errands had those in it, with the customer's buttons.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { doesJob, isOwnErrand, wasGivenJob } = await import('../src/lib/jobPeople.ts');
const { ownErrands } = await import('../src/lib/myErrands.ts');
const { jobRequestFromRow } = await import('../src/lib/supabase/mappers.ts');
const { requestRowColumns } = await import('../src/lib/supabase/requestRepository.ts');

const ordered = { customerId: 'me', providerId: 'somebody', workerId: 'somebody' };
const done = { customerId: 'somebody', providerId: 'me', workerId: 'me' };
const given = { customerId: 'somebody', providerId: 'business', workerId: 'me' };
const handedOn = { customerId: 'somebody', providerId: 'me', workerId: 'worker' };
const byColleague = { customerId: 'colleague' };

test('my errands are the ones I ordered, and the ones a colleague ordered for our business', () => {
  assert.deepEqual(
    [ordered, byColleague, done, given, handedOn].map((job) => isOwnErrand(job, 'me')),
    [true, true, false, false, false],
  );
});

test('a job is mine to do when my offer won it or my business gave it to me', () => {
  assert.deepEqual([ordered, byColleague, done, given, handedOn].map((job) => doesJob(job, 'me')), [
    false,
    false,
    true,
    true,
    true,
  ]);
  assert.deepEqual([done, given, handedOn].map((job) => wasGivenJob(job, 'me')), [false, true, false]);
  assert.equal(doesJob(byColleague, undefined), false);
});

test('the worker is read from the job, not only its provider', () => {
  assert.match(requestRowColumns, /jobs\([^)]*\bworker_id\b/);
  const job = jobRequestFromRow({
    id: 'request-1',
    customer_id: 'customer-1',
    status: 'assigned',
    urgency: 'standard',
    created_at: '2026-12-22T09:00:00Z',
    jobs: { provider_id: 'provider-1', worker_id: 'worker-1' },
  });
  assert.deepEqual([job.providerId, job.workerId], ['provider-1', 'worker-1']);
});

/** `rows` newest first, a page at a time, as the server answers. */
function reader(active, rows) {
  const asked = [];
  return {
    asked,
    getMyActiveJobs: async () => active,
    getMyRequestHistory: async ({ cursor, limit }) => {
      asked.push(cursor);
      return rows.filter((row) => cursor === undefined || row.createdAt.toISOString() < cursor).slice(0, limit);
    },
  };
}
const at = (minute, people) => ({ ...people, createdAt: new Date(Date.UTC(2026, 11, 22, 9, 59 - minute)) });

test('a page full of jobs done for others does not hide my own errands behind it', async () => {
  const rows = [at(0, done), at(1, given), at(2, done), at(3, ordered), at(4, done), at(5, ordered)];
  const source = reader([at(0, ordered), at(1, done)], rows);
  const mine = await ownErrands(source, 'me', 2);
  assert.deepEqual(
    mine.map((job) => [job.customerId, job.createdAt.getUTCMinutes()]),
    [
      ['me', 59],
      ['me', 56],
      ['me', 54],
    ],
  );
  assert.deepEqual(source.asked, [undefined, rows[1].createdAt.toISOString(), rows[3].createdAt.toISOString()]);
});

test('it stops asking when nothing is left', async () => {
  const source = reader([], [at(0, done)]);
  assert.deepEqual(await ownErrands(source, 'me', 2), []);
  assert.equal(source.asked.length, 1);
});
