// Unit tests for the assistant's action-card links. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { NAV_SECTIONS } from '../src/lib/access.ts';
import { actionHref } from '../src/lib/assistantLinks.ts';

const pages = new Set(NAV_SECTIONS.flatMap((section) => section.items.map((item) => item.href)));

test('a console page links, with a plain record id', () => {
  assert.equal(actionHref({ module: '/disputes', targetId: 'disp-1' }, pages), '/disputes/disp-1');
  assert.equal(actionHref({ module: '/sos' }, pages), '/sos');
  assert.equal(actionHref({ module: '/' , targetId: 'x' }, pages), '/');
});

test('anything that is not a console page gets no link', () => {
  for (const module of ['javascript:alert(1)', 'https://example.com', '//example.com', '/disputes/../x', 'disputes', '']) {
    assert.equal(actionHref({ module }, pages), undefined, module);
  }
});

test('a record id that is not plain falls back to the page itself', () => {
  for (const targetId of ['../admin-users', 'a/b', '?x=1', '#frag', 'a b', '', 'x'.repeat(65)]) {
    assert.equal(actionHref({ module: '/payments', targetId }, pages), '/payments', targetId);
  }
});
