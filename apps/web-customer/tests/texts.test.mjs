// What the website's texts may not say, wherever they are shown.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');

/** Every text with its place in the dictionary: `auth.title: Sign in to Suskii`. */
function* texts(node, path = '') {
  for (const [key, value] of Object.entries(node)) {
    const here = path === '' ? key : `${path}.${key}`;
    if (typeof value === 'string') yield `${here}: ${value}`;
    else if (value !== null && typeof value === 'object') yield* texts(value, here);
  }
}
const all = [...texts(en)];

// E1 (2026-12-22): the phone number page said people sign in with an Apple account.
test('no text names Apple, which this website offers nobody to sign in with', () => {
  assert.ok(all.length > 500);
  assert.deepEqual(all.filter((text) => /\bApple\b/.test(text)), []);
});
