// Unit tests for the console's prefix-search pattern. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { prefixPattern } from '../src/lib/prefixSearch.ts';

test('text becomes a prefix pattern', () => {
  assert.equal(prefixPattern('Ada'), 'Ada%');
  assert.equal(prefixPattern('  Ada Obi  '), 'Ada Obi%');
});

test('the PostgREST wildcard is dropped, so a prefix stays a prefix', () => {
  assert.equal(prefixPattern('*ada'), 'ada%');
  assert.equal(prefixPattern('a*d*a'), 'ada%');
  assert.equal(prefixPattern('* ada'), 'ada%');
});

test('the LIKE wildcards and the escape character match themselves', () => {
  assert.equal(prefixPattern('50%'), '50\\%%');
  assert.equal(prefixPattern('a_b'), 'a\\_b%');
  assert.equal(prefixPattern('a\\b'), 'a\\\\b%');
});

test('nothing left to match means no filter', () => {
  for (const value of [undefined, '', '   ', '*', '***', ' * ']) {
    assert.equal(prefixPattern(value), undefined, String(value));
  }
});
