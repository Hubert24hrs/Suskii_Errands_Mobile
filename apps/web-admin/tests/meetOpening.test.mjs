// Unit tests for the opening checklist and the testers. Run: npm test -w apps/web-admin
// The server's side is private.meet_readiness_state, admin_meet_readiness and admin_meet_testers
// (supabase/migrations/20261126120100_meet_v5_contract.sql and later).
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  OPENING_GOALS,
  OPENING_GROUPS,
  alsoForPlans,
  groupOf,
  missingFor,
} from '../src/lib/meetOpening.ts';
import { mapChecklistItem, mapTester } from '../src/lib/supabase/meetOpeningMappers.ts';
import { createMeetOpeningData } from '../src/mocks/meetOpeningData.ts';

const words = dict.meetSafety.checklist;
const demo = createMeetOpeningData(new Date('2026-12-22T09:00:00Z'));

// ---------------------------------------------------------------------- the server's own list

/** The checklist as the migrations leave it: lines are inserted, and some gain gates later. */
function serverLines() {
  const folder = new URL('../../../supabase/migrations/', import.meta.url);
  const lines = new Map();
  for (const file of readdirSync(folder).sort()) {
    const sql = readFileSync(new URL(file, folder), 'utf8');
    if (!sql.includes('private.meet_readiness')) continue;
    for (const [statement] of sql.matchAll(
      /^(?:INSERT INTO|UPDATE) private\.meet_readiness\b[\s\S]*?;$/gm,
    )) {
      const quoted = (text) => [...text.matchAll(/'([a-z0-9_]+)'/g)].map((m) => m[1]);
      if (statement.startsWith('INSERT')) {
        for (const [, item, gates, auto] of statement.matchAll(
          /\('([a-z0-9_]+)',\s*'[a-z0-9_]+',\s*ARRAY\[([^\]]+)\],\s*(true|false)/g,
        )) {
          lines.set(item, { gates: quoted(gates), auto: auto === 'true' });
        }
        continue;
      }
      const more = statement.match(/gates = gates \|\| ARRAY\[([^\]]+)\]/);
      if (!more) continue;
      for (const item of quoted(statement.match(/item IN \(([^)]+)\)/)[1])) {
        lines.get(item).gates.push(...quoted(more[1]));
      }
    }
  }
  return lines;
}
const server = serverLines();

test('every line the server has is explained in words, and says where to check it', () => {
  assert.ok(server.size >= 25, `only ${server.size} lines were found in the migrations`);
  assert.deepEqual(Object.keys(words.items).sort(), [...server.keys()].sort());
  for (const [item, line] of Object.entries(words.items)) {
    for (const part of ['name', 'means', 'where']) assert.ok(line[part], `${item}: ${part}`);
  }
});

test('the demo has the server\'s lines, needed for the same things and ticked by the same hands', () => {
  assert.deepEqual(
    Object.values(demo.checklist)
      .map(({ id, gates, auto }) => ({ id, gates, auto }))
      .sort((a, b) => a.id.localeCompare(b.id)),
    [...server]
      .map(([id, { gates, auto }]) => ({ id, gates, auto }))
      .sort((a, b) => a.id.localeCompare(b.id)),
  );
});

// ---------------------------------------------------------------------- what is still missing

const line = (id, gates, done = false) => ({ id, gates, done });

test('what is missing is counted for each thing apart, a line without words included', () => {
  const items = [
    line('backups_running', ['m1', 'm2', 'vip']),
    line('play_data_safety', ['m1'], true),
    line('something_new', ['m1']),
    line('products_created', ['m2_testers', 'm2', 'vip_testers', 'vip']),
    line('license_tests_passed', ['m2', 'vip'], true),
    line('billing_secret_set', ['m2_testers', 'm2']),
  ];
  const missing = (goal) => missingFor(items, goal).map((item) => item.id);
  assert.deepEqual(missing('m1'), ['backups_running', 'something_new']);
  assert.deepEqual(missing('vip_testers'), ['products_created']);
  assert.deepEqual(missing('vip'), ['backups_running', 'products_created']);
});

test('a list with nothing on it is not a list with nothing missing', () => {
  assert.equal(missingFor([], 'm1'), null);
  assert.equal(missingFor([line('products_created', ['vip'], true)], 'm1'), null);
  assert.deepEqual(missingFor([line('products_created', ['vip'], true)], 'vip'), []);
  for (const goal of OPENING_GOALS) assert.ok(words.goals[goal], goal);
});

test('every line stands once, and what only virtual coins need keeps nothing closed', () => {
  const groups = Object.groupBy(
    [...server].map(([id, { gates }]) => ({ id, gates })),
    groupOf,
  );
  assert.deepEqual(Object.keys(groups).sort(), [...OPENING_GROUPS].sort());
  for (const group of OPENING_GROUPS) assert.ok(words.groups[group], group);
  assert.deepEqual(
    groups.later.map((item) => item.id).sort(),
    ['billing_secret_set', 'counsel_cowrie_terms', 'rtdn_test_received'],
  );
  for (const goal of OPENING_GOALS) {
    const inTheWay = missingFor(
      [...server].map(([id, { gates }]) => ({ id, gates, done: false })),
      goal,
    );
    assert.ok(!inTheWay.some((item) => groupOf(item) === 'later'), goal);
  }
  assert.deepEqual(
    groups.meet.filter(alsoForPlans).map((item) => item.id).sort(),
    ['backups_running', 'supabase_plan_upgraded'],
  );
  assert.ok(!groups.plans.some(alsoForPlans), 'the paid plans do not need saying twice');
});

// ------------------------------------------------------------------------------- the rows

test('a line somebody changed says who, when and what they wrote', () => {
  assert.deepEqual(
    mapChecklistItem({
      item: 'play_data_safety',
      milestone: 'm1',
      gates: ['m1'],
      done: true,
      auto: false,
      note: 'Photos and messages are on the form.',
      set_by: 'staff-1',
      set_at: '2026-12-20T08:00:00Z',
    }),
    {
      id: 'play_data_safety',
      gates: ['m1'],
      done: true,
      auto: false,
      changedBy: 'staff-1',
      changedAt: new Date('2026-12-20T08:00:00Z'),
      note: 'Photos and messages are on the form.',
    },
  );
});

test('the notes the lines came with are for engineers and are not shown as somebody\'s', () => {
  const item = mapChecklistItem({
    item: 'csae_page_live',
    milestone: 'm1',
    gates: ['m1'],
    done: false,
    auto: false,
    note: 'ADR-0031: needs its published legal document',
    set_by: null,
    set_at: null,
  });
  assert.equal(item.note, undefined);
  assert.equal(item.changedAt, undefined);
  assert.equal(item.changedBy, undefined);
});

test('a line whose answer is not clearly yes is missing', () => {
  assert.equal(mapChecklistItem({ item: 'x', gates: ['m1'], done: null }).done, false);
  assert.deepEqual(mapChecklistItem({ item: 'x', done: true }).gates, []);
});

test('a tester may have no name, no note and nobody who added them', () => {
  assert.deepEqual(
    mapTester({
      user_id: 'person-1',
      display_name: 'Ada Okafor',
      country_code: 'NG',
      note: 'Small phone.',
      added_by: 'staff-1',
      added_at: '2026-12-14T10:00:00Z',
    }),
    {
      accountId: 'person-1',
      name: 'Ada Okafor',
      country: 'NG',
      note: 'Small phone.',
      addedBy: 'staff-1',
      addedAt: new Date('2026-12-14T10:00:00Z'),
    },
  );
  const bare = mapTester({
    user_id: 'person-2',
    display_name: null,
    country_code: null,
    note: null,
    added_by: null,
    added_at: '2026-12-14T10:00:00Z',
  });
  assert.equal(bare.name, undefined);
  assert.equal(bare.note, undefined);
  assert.equal(bare.addedBy, undefined);
});
