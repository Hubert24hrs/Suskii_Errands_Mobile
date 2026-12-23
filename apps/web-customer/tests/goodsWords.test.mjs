// What the provider's side says about the goods money (V4, 2026-12-22): a worker read "you are paid
// back exactly that", and the server pays the business that sent them.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const { goodsWords } = await import('../src/lib/goodsWords.ts');

/** The lines that say to whoever reads them that the money is theirs. */
const promises = (words) =>
  Object.keys(words)
    .filter((key) => /\byou are paid\b|\byour earnings\b/i.test(words[key]))
    .sort();

test('no line about the goods money promises it to a worker', () => {
  const own = goodsWords(en, false);
  assert.deepEqual(promises(own), ['approved', 'body', 'topUpDeclined', 'topUpExpired', 'topUpPaid']);
  const worker = goodsWords(en, true);
  assert.deepEqual(promises(worker), []);
  for (const key of promises(own)) assert.match(worker[key], /your business/i, key);
  assert.match(worker.body, /agree with them who pays before you buy anything/);
});

test("a worker's lines name the same amounts, and the other lines are the same", () => {
  const own = goodsWords(en, false);
  const worker = goodsWords(en, true);
  const amounts = (line) => (line.match(/\{\w+\}/g) ?? []).sort();
  for (const key of promises(own)) assert.deepEqual(amounts(worker[key]), amounts(own[key]), key);
  assert.equal(worker.pending, own.pending);
  assert.equal(worker.topUpRequested, own.topUpRequested);
});
