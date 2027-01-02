// The kinds of ID a form offers, what the server may say about them, and what counts as a number
// (src/lib/idTypes.ts). The same cases as packages/suskii_domain/test/id_type_test.dart and
// id_number_test.dart.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { repositoryFile, serverFunction } from './support/app.mjs';
import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const {
  FALLBACK_ID_TYPES,
  ID_TYPES_WITH_ISSUING_COUNTRY,
  KNOWN_ID_TYPES,
  cleanIdNumber,
  idKindWords,
  idNumberFits,
  idTypeDetailsFromWire,
  idTypeNeedsPhoto,
  isKnownIdType,
  offeredIdTypes,
} = await import('../src/lib/idTypes.ts');
const { countryPackFromBootstrap } = await import('../src/lib/supabase/mappers.ts');

/** A country's pack as the server sends it in `get_bootstrap`. */
const packOf = (code, client) =>
  countryPackFromBootstrap({ code, status: 'live', currency: { code: 'NGN' }, client }, []);

const NG = ['nin', 'passport', 'drivers_licence'];
const RW = ['national_id', 'passport', 'drivers_licence', 'resident_id', 'refugee_id'];
const nigeria = packOf('NG', { accepted_id_types: NG });
const rwanda = packOf('RW', { accepted_id_types: RW });

test('the lists are the ones of the app', () => {
  const dart = repositoryFile('packages/suskii_domain/lib/src/entities/id_type.dart');
  const listOf = (name) => {
    const found = dart.match(new RegExp(`${name} = <String>[[{]([^\\]}]*)`));
    assert.ok(found, name);
    return [...found[1].matchAll(/'([a-z_]+)'/g)].map((match) => match[1]);
  };
  assert.deepEqual(FALLBACK_ID_TYPES, listOf('fallbackIdTypes'));
  assert.deepEqual(KNOWN_ID_TYPES, listOf('knownIdTypes'));
  assert.deepEqual(ID_TYPES_WITH_ISSUING_COUNTRY, listOf('idTypesWithIssuingCountry'));
});

test('the pack decides which kinds there are and their order', () => {
  assert.deepEqual(offeredIdTypes(nigeria), NG);
  assert.deepEqual(offeredIdTypes(rwanda), RW);
  assert.deepEqual(offeredIdTypes(packOf('RW', { accepted_id_types: [...RW].reverse() })), [...RW].reverse());
  // An older server does not say.
  assert.deepEqual(offeredIdTypes(packOf('NG', {})), NG);
  // Without the start-up data nobody knows whose country it is, and nobody in Rwanda has a NIN.
  assert.deepEqual(offeredIdTypes(undefined), []);
  assert.deepEqual(offeredIdTypes(packOf('NG', { accepted_id_types: ['passport', 'nin', 'passport'] })), ['passport', 'nin']);
});

test('a kind without words is left out, and the server can bring them', () => {
  const kinds = ['alien_id', 'passport', 'nin_slip', 'cni'];
  assert.deepEqual(offeredIdTypes(packOf('KE', { accepted_id_types: kinds })), ['passport']);
  const details = {
    alien_id: { label: 'Alien ID', number_label: 'Alien ID number' },
    // The server has to name the kind and its number: one of them alone is not enough for a form.
    nin_slip: { label: 'NIN slip' },
    cni: { number_label: 'CNI number' },
    // Described, and not taken here.
    student_card: { label: 'Student card', number_label: 'Card number' },
  };
  const described = packOf('KE', { accepted_id_types: kinds, id_type_details: details });
  assert.deepEqual(offeredIdTypes(described), ['alien_id', 'passport']);
  assert.deepEqual(offeredIdTypes(packOf('KE', { accepted_id_types: ['alien_id'] })), []);
});

test('a known kind is known however it is written', () => {
  for (const written of ['drivers_licence', 'driversLicence', 'DRIVERS LICENCE', 'Passport', 'Ghana card']) {
    assert.equal(isKnownIdType(written), true, written);
  }
  for (const other of ['', '  ', '123', 'nin_slip', 'passports']) assert.equal(isKnownIdType(other), false, other);
});

test('every kind the site knows has words of its own', () => {
  for (const kind of KNOWN_ID_TYPES) {
    const words = idKindWords(en, kind, nigeria);
    assert.equal(words.label, en.provider.kyc.idTypes[kind], kind);
    for (const word of Object.values(words)) assert.ok(word.length > 2, kind);
  }
  assert.equal(idKindWords(en, 'nin', nigeria).label, 'National Identification Number (NIN)');
  assert.equal(idKindWords(en, 'nin', nigeria).keyboard, 'digits');
  assert.equal(idKindWords(en, 'passport', nigeria).keyboard, 'text');
  assert.equal(idKindWords(en, 'resident_id', rwanda).label, 'Resident ID card (foreign residents)');
  assert.equal(idKindWords(en, 'refugee_id', rwanda).label, 'Refugee ID card');
  assert.equal(idKindWords(en, 'national_id', rwanda).numberHint, 'The number on your card');
});

test('what the server says about a kind takes the place of the words of the site', () => {
  const pack = packOf('NG', {
    accepted_id_types: NG,
    id_type_details: {
      nin: {
        label: 'NIN, as on the slip',
        number_label: 'Your NIN',
        number_hint: ' 11 digits ',
        keyboard: 'text',
        photo: 'none',
        photo_hint: 'The slip',
      },
      passport: { photo_hint: 'The page with the two lines' },
    },
  });
  assert.deepEqual(idKindWords(en, 'nin', pack), {
    label: 'NIN, as on the slip',
    numberLabel: 'Your NIN',
    numberHint: '11 digits',
    keyboard: 'text',
    photoHint: 'The slip',
  });
  assert.equal(idTypeNeedsPhoto(pack, 'nin'), false);
  assert.equal(idTypeNeedsPhoto(pack, 'passport'), true);
  // What it does not say stays as it is.
  const passport = idKindWords(en, 'passport', pack);
  assert.equal(passport.photoHint, 'The page with the two lines');
  assert.equal(passport.label, 'International passport');
});

test('what cannot be read is as if the server had said nothing', () => {
  for (const value of [null, undefined, '', 'nin', 12, 1.5, true, [], ['nin', { label: 'NIN' }], {}]) {
    assert.deepEqual(idTypeDetailsFromWire(value), {}, JSON.stringify(value));
    assert.deepEqual(offeredIdTypes(packOf('NG', { accepted_id_types: NG, id_type_details: value })), NG);
  }
  const details = idTypeDetailsFromWire({
    nin: null,
    bvn: 'eleven digits',
    voters_card: 11,
    ghana_card: ['label', 'Ghana Card'],
    sa_id: { label: 'South African ID', number_label: '   ', number_hint: 11, keyboard: 'phone', photo_hint: ['a'] },
  });
  assert.deepEqual(Object.keys(details), ['sa_id']);
  assert.equal(details.sa_id.label, 'South African ID');
  for (const unsaid of ['numberLabel', 'numberHint', 'keyboard', 'photoHint']) {
    assert.equal(details.sa_id[unsaid], undefined, unsaid);
  }
  // Only the word "none" takes the photo away.
  for (const photo of ['required', 'optional', 'None', 'no', '', false, 0, null, undefined]) {
    assert.equal(idTypeDetailsFromWire({ nin: { photo } }).nin.needsPhoto, true, String(photo));
  }
});

// A NIN of five digits went from the website to an officer as if it were one.
test('a Nigerian NIN and a BVN have eleven digits, however they are spaced or copied', () => {
  for (const kind of ['nin', 'bvn']) {
    for (const typed of ['12345678901', ' 1234-567 8901 ', '1234/567.8901', '\u200B12345678901', '123\u00A0456\u00A078901', '1234\u20115678\u2013901', '\uFEFF1234567\u202F8901\u2069', '12345678901\u2028']) {
      assert.equal(idNumberFits(nigeria, kind, typed), true, JSON.stringify(typed));
    }
    for (const typed of ['', '12345', '123456789012', '1234567890A', '12345678901#', '12345_678901', '1234567890\u0661', '1234567890O']) {
      assert.equal(idNumberFits(nigeria, kind, typed), false, JSON.stringify(typed));
    }
  }
});

test('of anything else only an empty number is turned away', () => {
  assert.equal(idNumberFits(nigeria, 'passport', 'B1234'), true);
  assert.equal(idNumberFits(nigeria, 'voters_card', '12345'), true);
  // Another country calls its own number a NIN, and Rwanda's numbers have no set length.
  assert.equal(idNumberFits(packOf('UG', {}), 'nin', 'CM12345678ABCD'), true);
  for (const typed of ['1', '12345', '1199780012345678']) assert.equal(idNumberFits(rwanda, 'national_id', typed), true);
  assert.equal(idNumberFits(nigeria, 'alien_id', 'AB#1'), true);
  for (const nothing of ['', '  ', ' - ', '\u200B', '\u00A0./']) {
    assert.equal(idNumberFits(nigeria, 'passport', nothing), false);
    assert.equal(idNumberFits(rwanda, 'national_id', nothing), false);
  }
});

test('a number loses here what it loses on the server', () => {
  /** The characters a bracket expression such as `[\u00A0\u2000-\u200A]` names. */
  const charactersOf = (sql) =>
    [...sql.matchAll(/\\u([0-9A-F]{4})(?:-\\u([0-9A-F]{4}))?/g)].flatMap(([, first, last = first]) => {
      const [from, to] = [parseInt(first, 16), parseInt(last, 16)];
      return Array.from({ length: to - from + 1 }, (_, i) => String.fromCharCode(from + i));
    });
  const dropped = [
    ...charactersOf(serverFunction('private.without_invisible')),
    ...charactersOf(serverFunction('private.check_id_number')),
  ];
  for (const known of ['\u200B', '\uFEFF', '\u00A0', '\u2013']) assert.ok(dropped.includes(known));
  assert.ok(dropped.length > 50);
  for (const character of [...dropped, ' ', '\t', '\n', '.', '/', '-']) {
    assert.equal(cleanIdNumber(`12${character}34`), '1234', `U+${character.charCodeAt(0).toString(16)}`);
  }
  assert.ok(serverFunction('private.normalise_identifier').includes('./-'));
  // Nothing else: what can be read stays, for the server to judge.
  assert.equal(cleanIdNumber('Aé1_#\u0661'), 'Aé1_#\u0661');
});
