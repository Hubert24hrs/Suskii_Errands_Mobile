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

test('of those waiting for us, the urgent and then the oldest come first', () => {
  const rows = [
    ticket('recent', 'open', { createdAt: at(7), updatedAt: at(7) }),
    ticket('old', 'open', { createdAt: at(2), updatedAt: at(2) }),
    ticket('urgent', 'waiting_on_support', { priority: 'high', createdAt: at(8), updatedAt: at(8) }),
  ];
  assert.deepEqual(sortTickets(rows).map((t) => t.id), ['urgent', 'old', 'recent']);
});

test('writing twice, or being taken by a colleague, does not send a ticket to the back', () => {
  // A second message makes an open ticket `waiting_on_support`; both changes move `updated_at`.
  const wroteTwice = ticket('a', 'waiting_on_support', { createdAt: at(8), updatedAt: at(12) });
  const taken = ticket('b', 'open', { createdAt: at(9), updatedAt: at(13), assignedToAdminId: 'a1' });
  const takenThenWrote = ticket('c', 'waiting_on_support', {
    createdAt: at(10), updatedAt: at(14), assignedToAdminId: 'a1',
  });
  const untouched = ticket('d', 'open', { createdAt: at(11), updatedAt: at(11) });
  assert.deepEqual(
    sortTickets([untouched, takenThenWrote, taken, wroteTwice]).map((t) => t.id),
    ['a', 'b', 'c', 'd'],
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
