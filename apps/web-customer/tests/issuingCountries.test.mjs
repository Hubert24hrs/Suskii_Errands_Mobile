// "Issued by" on the ID form (src/lib/issuingCountries.ts): the countries the server takes, under the
// names the app has, and how the search finds them.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { repositoryFile, serverFunction } from './support/app.mjs';
import './support/site.mjs';

const { ISSUING_COUNTRIES, countryByCode, countryMatches } = await import('../src/lib/issuingCountries.ts');

const found = (typed) => ISSUING_COUNTRIES.filter((country) => countryMatches(country, typed)).map(({ code }) => code);

test('the list has exactly the countries the server takes', () => {
  const codes = [...serverFunction('private.iso_country_code').matchAll(/'([^']*)'/g)]
    .flatMap(([, text]) => text.trim().split(/ +/))
    .filter((word) => word !== '');
  // Not one word of the list may escape the reading above.
  for (const code of codes) assert.match(code, /^[A-Z]{2}$/);
  assert.ok(codes.length > 200);
  assert.equal(new Set(codes).size, codes.length);
  assert.deepEqual(ISSUING_COUNTRIES.map(({ code }) => code).sort(), [...codes].sort());
});

test('the names and their order are the ones of the app', () => {
  const dart = repositoryFile('packages/suskii_domain/lib/src/entities/issuing_country.dart');
  const text = `(?:'((?:[^'\\\\]|\\\\.)*)'|"((?:[^"\\\\]|\\\\.)*)")`;
  const entry = new RegExp(`IssuingCountry\\(\\s*'([A-Z]{2})',\\s*${text}(?:,\\s*<String>\\[([^\\]]*)\\],?)?\\s*\\)`, 'g');
  const app = [...dart.slice(dart.indexOf('issuingCountries = ')).matchAll(entry)].map(([, code, a, b, others = '']) => ({
    code,
    name: a ?? b,
    otherNames: [...others.matchAll(/'([^']*)'/g)].map((match) => match[1]),
  }));
  assert.equal(app.length, 250);
  assert.deepEqual(ISSUING_COUNTRIES.map(({ otherNames = [], ...rest }) => ({ ...rest, otherNames })), app);
});

test('a country is found by its two letters', () => {
  assert.equal(countryByCode('NG')?.name, 'Nigeria');
  assert.equal(countryByCode('CI')?.name, "Côte d'Ivoire");
  for (const none of ['XX', 'ng', '', undefined]) assert.equal(countryByCode(none), undefined);
});

test('the search finds a country by a part of its name, its letters, or what people call it', () => {
  assert.equal(found('').length, 250);
  assert.equal(found('  ').length, 250);
  assert.deepEqual(found('nigeria'), ['NG']);
  assert.deepEqual(found(' NIGER '), ['NE', 'NG']);
  assert.deepEqual(found('south afr'), ['ZA']);
  for (const nothing of ['nowhere', '123', '!']) assert.deepEqual(found(nothing), []);

  for (const typed of ["Côte d'Ivoire", 'cote d ivoire', 'COTE D’IVOIRE', 'cote divoire', 'co\u0302te', 'ivory coast']) {
    assert.deepEqual(found(typed), ['CI'], typed);
  }
  for (const typed of ['Trinidad & Tobago', 'trinidad and tobago', 'trinidad tobago']) assert.deepEqual(found(typed), ['TT'], typed);
  assert.deepEqual(found('St. Lucia'), ['LC']);
  assert.deepEqual(found('saint lucia'), ['LC']);
  assert.deepEqual(found('sao tome'), ['ST']);
  assert.deepEqual(found('turkiye'), ['TR']);
  assert.deepEqual(found('turkey'), ['TR']);
  assert.deepEqual(found('England'), ['GB']);
  assert.deepEqual(found('usa'), ['US']);
  assert.deepEqual(found('congo'), ['CD', 'CG']);
  assert.ok(found('uk').includes('GB'));
  assert.ok(found('gh').includes('GH'));
});
