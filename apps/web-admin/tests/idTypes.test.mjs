// Unit tests for how an officer reads the kind of an ID number. Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { dict } from '../src/lib/i18n.ts';
import { humaniseIdType, idTypeLabel, namesItsCountry } from '../src/lib/idTypes.ts';

const labels = dict.verification.id.types;

test("every kind in the server's packs has its own label", () => {
  assert.equal(idTypeLabel(labels, 'nin'), 'National Identification Number (NIN)');
  assert.equal(idTypeLabel(labels, 'bvn'), 'Bank Verification Number (BVN)');
  assert.equal(idTypeLabel(labels, 'voters_card'), "Voter's card");
  assert.equal(idTypeLabel(labels, 'drivers_licence'), "Driver's licence");
  assert.equal(idTypeLabel(labels, 'passport'), 'International passport');
  assert.equal(idTypeLabel(labels, 'national_id'), 'National ID');
  assert.equal(idTypeLabel(labels, 'ghana_card'), 'Ghana Card');
  assert.equal(idTypeLabel(labels, 'sa_id'), 'South African ID');
  assert.equal(idTypeLabel(labels, 'resident_id'), 'Resident ID card (foreign residents)');
  assert.equal(idTypeLabel(labels, 'refugee_id'), 'Refugee ID card');
});

test('the same names as in the app and on the website', () => {
  const words = readFileSync(new URL('../../../packages/suskii_l10n/lib/l10n/app_en.arb', import.meta.url), 'utf8');
  const app = JSON.parse(words);
  const keys = { nin: 'idNin', bvn: 'idBvn', voters_card: 'idVotersCard', drivers_licence: 'idDriversLicence', passport: 'idPassport', national_id: 'idNationalId', ghana_card: 'idGhanaCard', sa_id: 'idSaId', resident_id: 'idResidentId', refugee_id: 'idRefugeeId' };
  assert.deepEqual(Object.keys(labels).sort(), Object.keys(keys).sort());
  for (const [kind, key] of Object.entries(keys)) assert.equal(labels[kind], app[key], key);
});

test('a country is named for a passport and a licence, however the kind is spelt', () => {
  for (const kind of ['passport', 'drivers_licence', 'driversLicense', 'intl_passport']) {
    assert.equal(namesItsCountry(kind), true, kind);
  }
  for (const kind of ['nin', 'bvn', 'voters_card', 'national_id', 'resident_id', '']) {
    assert.equal(namesItsCountry(kind), false, kind);
  }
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
