// Unit tests for the SOS queue's rules and row mappers. Run: npm test -w apps/web-admin
// Statuses are `sos_status`; the emergency numbers are shaped as the country packs store them
// (supabase/seed/01_reference.sql, `config.client.emergency_numbers`).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { isOpenSos, sosActions, telHref } from '../src/lib/sos.ts';
import { emergencyNumbersFromConfig, sosStatusFromWire } from '../src/lib/supabase/sosMappers.ts';
import { PERMISSIONS } from '../src/mocks/repos/permissions.ts';

test('every sos_status keeps its own meaning; dispatched and false_alarm are not folded away', () => {
  assert.equal(sosStatusFromWire('open'), 'active');
  assert.equal(sosStatusFromWire('acknowledged'), 'acknowledged');
  assert.equal(sosStatusFromWire('dispatched'), 'dispatched');
  assert.equal(sosStatusFromWire('resolved'), 'resolved');
  assert.equal(sosStatusFromWire('false_alarm'), 'false_alarm');
});

test('a status the console does not know reads as active, never as closed', () => {
  assert.equal(sosStatusFromWire('something_new'), 'active');
  assert.equal(sosStatusFromWire(null), 'active');
});

test('open is every status before closing', () => {
  assert.equal(isOpenSos('active'), true);
  assert.equal(isOpenSos('acknowledged'), true);
  assert.equal(isOpenSos('dispatched'), true);
  assert.equal(isOpenSos('resolved'), false);
  assert.equal(isOpenSos('false_alarm'), false);
});

test('before Acknowledge, only Acknowledge and closing: anything else would acknowledge unasked', () => {
  assert.deepEqual(sosActions('active'), {
    acknowledge: true,
    dispatch: false,
    addNote: false,
    close: true,
  });
});

test('an acknowledged alert can be marked dispatched, take a note, or be closed', () => {
  assert.deepEqual(sosActions('acknowledged'), {
    acknowledge: false,
    dispatch: true,
    addNote: true,
    close: true,
  });
  assert.deepEqual(sosActions('dispatched'), {
    acknowledge: false,
    dispatch: false,
    addNote: true,
    close: true,
  });
});

test('a closed alert offers nothing', () => {
  for (const status of ['resolved', 'false_alarm']) {
    assert.deepEqual(sosActions(status), {
      acknowledge: false,
      dispatch: false,
      addNote: false,
      close: false,
    });
  }
});

test('an E.164 number becomes a tel: link', () => {
  assert.equal(telHref('+2348000142101'), 'tel:+2348000142101');
  assert.equal(telHref('+234 800 014 2101'), 'tel:+2348000142101');
});

test('anything that is not an E.164 number gets no link', () => {
  assert.equal(telHref(''), undefined);
  assert.equal(telHref('08000142101'), undefined);
  assert.equal(telHref('+0123456789'), undefined);
  assert.equal(telHref('+12'), undefined);
  assert.equal(telHref('+2348000142101;ext=1'), undefined);
  assert.equal(telHref('javascript:alert(1)'), undefined);
});

test('emergency numbers are read from the pack in order', () => {
  const config = {
    client: {
      support_phone: '+2340000000000',
      emergency_numbers: [
        { label_key: 'emergencyGeneral', number: '112' },
        { label_key: 'emergencyPolice', number: ' 199 ' },
      ],
    },
  };
  assert.deepEqual(emergencyNumbersFromConfig(config), [
    { labelKey: 'emergencyGeneral', number: '112' },
    { labelKey: 'emergencyPolice', number: '199' },
  ]);
});

test('a pack without emergency numbers, or a malformed one, gives none', () => {
  assert.deepEqual(emergencyNumbersFromConfig(null), []);
  assert.deepEqual(emergencyNumbersFromConfig({}), []);
  assert.deepEqual(emergencyNumbersFromConfig({ client: {} }), []);
  assert.deepEqual(emergencyNumbersFromConfig({ client: { emergency_numbers: 'x' } }), []);
  assert.deepEqual(
    emergencyNumbersFromConfig({
      client: { emergency_numbers: [null, 'x', { label_key: 'emergencyFire' }, { number: '' }] },
    }),
    [],
  );
});

test('an entry without a label keeps its number', () => {
  assert.deepEqual(emergencyNumbersFromConfig({ client: { emergency_numbers: [{ number: '112' }] } }), [
    { labelKey: '', number: '112' },
  ]);
});

test("the raiser's number is offered to the roles sos_contact_phone answers, and no others", () => {
  for (const role of ['super_admin', 'country_admin', 'support_agent']) {
    assert.ok(PERMISSIONS['sos.contact'].includes(role), role);
  }
  for (const role of ['finance_officer', 'dispute_officer', 'verification_officer', 'meet_moderator']) {
    assert.ok(!PERMISSIONS['sos.contact'].includes(role), role);
  }
});
