// Unit tests for how an officer reads the kind of an ID number. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { humaniseIdType, idTypeLabel } from '../src/lib/idTypes.ts';

const labels = dict.verification.details.idTypes;

test("every kind in the server's packs has its own label", () => {
  assert.equal(idTypeLabel(labels, 'nin'), 'National Identity Number (NIN)');
  assert.equal(idTypeLabel(labels, 'bvn'), 'Bank Verification Number (BVN)');
  assert.equal(idTypeLabel(labels, 'voters_card'), "Voter's card");
  assert.equal(idTypeLabel(labels, 'drivers_licence'), "Driver's licence");
  assert.equal(idTypeLabel(labels, 'passport'), 'International passport');
  assert.equal(idTypeLabel(labels, 'national_id'), 'National ID');
  assert.equal(idTypeLabel(labels, 'ghana_card'), 'Ghana Card');
  assert.equal(idTypeLabel(labels, 'sa_id'), 'South African ID');
});

test('a number on file under an older spelling reads the same', () => {
  assert.equal(idTypeLabel(labels, 'votersCard'), "Voter's card");
  assert.equal(idTypeLabel(labels, 'driversLicence'), "Driver's licence");
  assert.equal(idTypeLabel(labels, 'drivers_license'), "Driver's licence");
  assert.equal(idTypeLabel(labels, 'intl_passport'), 'International passport');
  assert.equal(idTypeLabel(labels, 'NATIONAL_ID'), 'National ID');
});

test('a kind with no label reads as words, not as a key', () => {
  assert.equal(idTypeLabel(labels, 'alien_id'), 'Alien ID');
  assert.equal(idTypeLabel(labels, 'residencePermit'), 'Residence permit');
  assert.equal(humaniseIdType('ECOWAS-card'), 'Ecowas card');
  assert.equal(humaniseIdType(''), '');
  assert.equal(humaniseIdType('___'), '___');
});
