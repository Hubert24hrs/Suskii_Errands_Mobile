// The rule the app and the website share for a typed mobile number (OD-79). Every case of
// packages/suskii_domain/test/contact_phone_test.dart, one for one, so the two cannot drift.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { CALLING_CODES, dialCodeOptions, mobileNumberToE164 } = await import('../src/lib/contactPhone.ts');
const { SERVED_COUNTRIES, phoneCountry } = await import('../src/lib/deviceCountry.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');

const e164 = (input, dialCode) => mobileNumberToE164(input, dialCode);

test('a Nigerian number typed nationally loses one trunk 0', () => {
  assert.equal(e164('08031234567', '234'), '+2348031234567');
  assert.equal(e164('0803 123 4567', '+234'), '+2348031234567');
  assert.equal(e164('8031234567', '234'), '+2348031234567');
});

test('spaces, dots, dashes and brackets are ignored', () => {
  assert.equal(e164('(0803) 123-4567', '234'), '+2348031234567');
  assert.equal(e164('0803.123.4567', '234'), '+2348031234567');
  assert.equal(e164(' +234 (803) 123-4567 ', '250'), '+2348031234567');
});

test('a leading + is already international; 00 stands for +', () => {
  assert.equal(e164('+2348031234567', '250'), '+2348031234567');
  assert.equal(e164('002348031234567', '250'), '+2348031234567');
  assert.equal(e164('00250781234567', '234'), '+250781234567');
});

test('a Rwandan number has nine digits after +250', () => {
  assert.equal(e164('0781234567', '250'), '+250781234567');
  assert.equal(e164('781 234 567', '+250'), '+250781234567');
  assert.equal(e164('+250 781 234 567', '234'), '+250781234567');
  assert.equal(e164('078123456', '250'), null);
  assert.equal(e164('07812345678', '250'), null);
  assert.equal(e164('+25078123456', '234'), null);
});

test('a Nigerian number has exactly ten digits after +234', () => {
  assert.equal(e164('0803123456', '234'), null);
  assert.equal(e164('080312345678', '234'), null);
  assert.equal(e164('+23480312345678', '234'), null);
  // A trunk 0 written after +234 is not dropped.
  assert.equal(e164('+234 0803 123 4567', '234'), null);
});

// Ten digits since 31 January 2021, the 0 among them. Without it the number saved was somebody
// else's or nobody's.
test('an Ivorian number keeps its 0 after +225', () => {
  assert.equal(e164('07 01 23 45 67', '225'), '+2250701234567');
  assert.equal(e164('0501234567', '+225'), '+2250501234567');
  assert.equal(e164('+225 07 01 23 45 67', '234'), '+2250701234567');
  assert.equal(e164('701234567', '225'), null);
  assert.equal(e164('+225701234567', '225'), null);
});

test('another chosen code takes 6 to 12 digits after it', () => {
  assert.equal(e164('024 123 4567', '233'), '+233241234567');
  assert.equal(e164('0123456', '233'), '+233123456');
  assert.equal(e164('0123456789012', '233'), '+233123456789012');
  assert.equal(e164('012345', '233'), null);
  assert.equal(e164('01234567890123', '233'), null);
  assert.equal(e164('1234567890123', '233'), null);
});

test('another code typed with + is held to what the server accepts', () => {
  assert.equal(e164('+44 7911 123456', '234'), '+447911123456');
  assert.equal(e164('+1234567', '234'), '+1234567');
  assert.equal(e164('+123456', '234'), null);
  assert.equal(e164('+4479111234567890', '234'), null);
});

test('anything else is not a number', () => {
  assert.equal(e164('', '234'), null);
  assert.equal(e164('0', '234'), null);
  assert.equal(e164('0803 ABC 4567', '234'), null);
  assert.equal(e164('++2348031234567', '234'), null);
  assert.equal(e164('0803+1234567', '234'), null);
  assert.equal(e164('+0803 123 4567', '234'), null);
  assert.equal(e164('08031234567', ''), null);
  assert.equal(e164('08031234567', 'NG'), null);
});

// The two open countries were offered and nothing else (2026-12-22), so a Kenyan's 0712 345 678 was
// saved as a Rwandan number, which is a stranger's.
test('the picker offers the code of every country with a pack, starting at the one asked for', () => {
  const ng = dialCodeOptions('NG');
  assert.deepEqual(ng.options.map((o) => o.countryCode).sort(), [...SERVED_COUNTRIES].sort());
  assert.deepEqual(ng.selected, { countryCode: 'NG', dialCode: '+234' });
  assert.deepEqual(dialCodeOptions(' rw ').selected, { countryCode: 'RW', dialCode: '+250' });
  assert.deepEqual(dialCodeOptions('KE').selected, { countryCode: 'KE', dialCode: '+254' });
});

test('a country without a pack, or none at all, starts at Nigeria', () => {
  for (const country of ['', 'US']) {
    assert.deepEqual(dialCodeOptions(country).selected, { countryCode: 'NG', dialCode: '+234' }, country);
  }
});

test("a new account's number starts on the code of where the person is, when that is not open", () => {
  const open = ['NG', 'RW'];
  assert.equal(phoneCountry('RW', 'KE', open), 'KE');
  // On a trip to the other open country, or somewhere the browser does not name.
  assert.equal(phoneCountry('NG', 'RW', open), 'NG');
  assert.equal(phoneCountry('NG', null, open), 'NG');
  // Before the server has said which are open.
  assert.equal(phoneCountry('NG', 'KE', undefined), 'NG');

  const numberOf = (account, here, typed) =>
    e164(typed, dialCodeOptions(phoneCountry(account, here, open)).selected.dialCode);
  assert.equal(numberOf('RW', 'KE', '0712 345 678'), '+254712345678');
  assert.equal(numberOf('NG', 'CI', '07 01 23 45 67'), '+2250701234567');
});

// B19 (2026-12-22): the example was Nigerian wherever somebody lived, and written in a form the
// form did not take.
test('each open country has an example, and it is a number the field takes', () => {
  assert.deepEqual(Object.keys(en.contactPhone.examples).sort(), ['NG', 'RW']);
  for (const [country, example] of Object.entries(en.contactPhone.examples)) {
    assert.notEqual(e164(example.replace('e.g. ', ''), CALLING_CODES[country]), null, country);
  }
});
