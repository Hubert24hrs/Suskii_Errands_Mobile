// Unit tests for who a support ticket waits for and the list's order. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import {
  TICKET_FILTERS,
  matchesTicketFilter,
  sortTickets,
  ticketStatusFromWire,
  waitsForStaff,
} from '../src/lib/supportTickets.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

const at = (hour) => new Date(Date.UTC(2026, 11, 20, hour));
const ticket = (id, status, over = {}) => ({
  id, userId: 'u1', userName: 'A customer', country: 'NG', subject: 'Help', status,
  priority: 'normal', createdAt: at(1), updatedAt: at(1), messages: [], ...over,
});

test('the two waiting states stay apart, and an assignee does not hide them', () => {
  assert.equal(ticketStatusFromWire('open'), 'open');
  assert.equal(ticketStatusFromWire('waiting_on_support'), 'waiting_on_support');
  assert.equal(ticketStatusFromWire('waiting_on_user'), 'waiting_on_user');
  assert.equal(ticketStatusFromWire('resolved'), 'closed');
  assert.equal(ticketStatusFromWire('closed'), 'closed');
  assert.equal(ticketStatusFromWire('something_new'), 'waiting_on_support');
  assert.ok(waitsForStaff('open') && waitsForStaff('waiting_on_support'));
  assert.ok(!waitsForStaff('waiting_on_user') && !waitsForStaff('closed'));
});

test('a customer who has replied comes up to the top, assigned or not', () => {
  const answered = ticket('answered', 'waiting_on_user', { updatedAt: at(9) });
  const closed = ticket('closed', 'closed', { updatedAt: at(10) });
  const replied = ticket('replied', 'waiting_on_support', { assignedToAdminId: 'a1', updatedAt: at(8) });
  assert.deepEqual(
    sortTickets([closed, answered, replied]).map((t) => t.id),
    ['replied', 'answered', 'closed'],
  );
});

test('of those waiting for us, the urgent and then the longest waiting come first', () => {
  const rows = [
    ticket('new-recent', 'open', { createdAt: at(7), updatedAt: at(7) }),
    ticket('replied-early', 'waiting_on_support', { updatedAt: at(3) }),
    // Picked up at 9, but nobody has answered since 2.
    ticket('new-old', 'open', { createdAt: at(2), updatedAt: at(9) }),
    ticket('urgent', 'waiting_on_support', { priority: 'high', updatedAt: at(8) }),
  ];
  assert.deepEqual(
    sortTickets(rows).map((t) => t.id),
    ['urgent', 'new-old', 'replied-early', 'new-recent'],
  );
});

test('the filters cover every status once, and each has its words', () => {
  for (const status of ['open', 'waiting_on_support', 'waiting_on_user', 'closed']) {
    assert.equal(TICKET_FILTERS.filter((f) => f !== 'all' && matchesTicketFilter(status, f)).length, 1);
    assert.ok(matchesTicketFilter(status, 'all'));
    assert.ok(dict.support.statuses[status], status);
  }
  for (const filter of TICKET_FILTERS) assert.ok(dict.support.filters[filter], filter);
});

test('assigning is offered only to roles the server takes as an assignee', () => {
  assert.deepEqual(PERMISSIONS['support.assign'], ['super_admin', 'support_agent']);
  assert.ok(PERMISSIONS['support.manage'].includes('country_admin'));
});
