// The console sends staff to runbooks by number. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';

const folder = new URL('../../../docs/runbooks/', import.meta.url);
const runbooks = readdirSync(folder);

/** One section of a runbook, from its heading to the next one of the same level. */
function section(id, heading) {
  const file = runbooks.find((name) => name.startsWith(`${id}-`));
  const text = readFileSync(new URL(file, folder), 'utf8').replaceAll('\r\n', '\n');
  const start = text.indexOf(`\n## ${heading}\n`);
  assert.ok(start >= 0, `${id} has no section "${heading}"`);
  const end = text.indexOf('\n## ', start + 1);
  return text.slice(start, end < 0 ? undefined : end);
}

/** Every string in the dictionary, with its path. */
function strings(node, path = '') {
  if (typeof node === 'string') return [[path, node]];
  return Object.entries(node).flatMap(([key, value]) => strings(value, `${path}.${key}`));
}

test('every runbook the console names exists', () => {
  const named = strings(dict).flatMap(([path, text]) =>
    [...text.matchAll(/RB-\d\d/g)].map(([id]) => [path, id]),
  );
  assert.ok(named.length > 0);
  for (const [path, id] of named) {
    assert.ok(runbooks.some((file) => file.startsWith(`${id}-`)), `${path} names ${id}`);
  }
});

test('somebody locked out is told whom to ask and where the steps are', () => {
  assert.match(dict.auth.lockedOut, /password/);
  assert.match(dict.auth.lockedOut, /authenticator/);
  assert.match(dict.auth.lockedOut, /super admin.*RB-01/);
});

test('RB-01 has the steps the lock-out screen sends people to', () => {
  const steps = section('RB-01', 'A member of staff is locked out');
  assert.match(steps, /auth\.mfa_factors/, 'the lost authenticator');
  assert.match(steps, /Forgot password/, 'the forgotten password');
});

test('RB-01 says how to stop an account, which signing somebody out does not do', () => {
  assert.match(dict.directory.signOut.limits, /RB-01/);
  const steps = section('RB-01', 'Stopping an account');
  assert.match(steps, /banned_until/);
  assert.match(steps, /Sign out everywhere/);
});

test('every queue on the overview is in the daily look, by the name on its card', () => {
  const look = section('RB-01', 'The queues, every day');
  const cards = Object.entries(dict.dashboard.waiting).filter(
    ([key]) => key !== 'title' && !key.endsWith('Hint'),
  );
  assert.ok(cards.length >= 6);
  for (const [, card] of cards) {
    assert.ok(look.includes(`| ${card} |`), `"${card}" is not in RB-01's daily look`);
  }
});

test('the copies of personal data have a weekly step, as their card says', () => {
  assert.match(dict.dashboard.waiting.exportsHint, /weekly step in the runbooks/);
  assert.match(
    section('RB-01', 'Copies of personal data, every week'),
    /private\.collect_personal_data/,
  );
});
