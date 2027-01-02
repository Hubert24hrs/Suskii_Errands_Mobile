// What the ID form asks for, what it says by itself, what it sends, and where a refusal is shown
// (src/lib/idForm.ts). Mirrors apps/mobile/test/features/provider_id_form_test.dart.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { AppError } = await import('../src/mocks/errors.ts');
const { default: en } = await import('../src/lib/i18n/en.ts');
const { ANOTHER_ID, IDENTITY_FIELDS, emptyAnswers, identityFieldOf, identityInput, idQuestions, kycFile, missingAnswers, refusedForm } =
  await import('../src/lib/idForm.ts');
const { idStateOf } = await import('../src/lib/idState.ts');

const t = en.provider.kyc.id;
const NG = { countryCode: 'NG', acceptedIdTypes: ['nin', 'passport', 'drivers_licence'] };
const RW = { countryCode: 'RW', acceptedIdTypes: ['national_id', 'passport', 'drivers_licence', 'resident_id', 'refugee_id'] };
const start = (countryPack = NG, more = {}) => ({
  countryPack,
  featureFlags: {},
  user: { countryCode: countryPack.countryCode },
  ...more,
});
const NOTHING_WANTED = { photo: false, details: false };

const step = (kind, status, more) => ({ kind, status, required: true, attemptCount: 1, ...more });
/** The state of somebody whose two halves stand like this. */
const state = (number, photo, idType, reason) =>
  idStateOf({
    number: step('government_id', number, { idType, rejectionReasonKey: reason }),
    photo: step('id_document_capture', photo, { rejectionReasonKey: reason }),
  });
const FRESH = state('not_started', 'not_started');

const asked = (id, answers = {}, { wanted = NOTHING_WANTED, from = start() } = {}) =>
  idQuestions(id, { ...emptyAnswers(id), ...answers }, wanted, from);

test('each state asks for what is still wanted, and for nothing else', () => {
  const all = { number: true, details: false, photo: true };
  assert.deepEqual(asked(FRESH), { ...all, kind: undefined, country: undefined });
  assert.deepEqual(asked(FRESH, { kind: 'nin' }), { ...all, kind: 'nin', country: undefined });
  // Somebody sent the number alone: only the photo, for the kind that is on file.
  const photoAlone = { number: false, details: false, photo: true, country: undefined };
  assert.deepEqual(asked(state('in_progress', 'not_started', 'nin')), { ...photoAlone, kind: 'nin' });
  // Also a kind the country no longer offers.
  assert.deepEqual(asked(state('in_progress', 'not_started', 'bvn')), { ...photoAlone, kind: 'bvn' });
  // And one the server does not name.
  assert.deepEqual(asked(state('in_review', 'not_started')), { ...photoAlone, kind: undefined });
  // The number was refused, and the photo stays.
  const numberAlone = state('rejected', 'in_review', undefined, 'kycRejectMismatch');
  assert.deepEqual(asked(numberAlone, { kind: 'nin' }), { ...all, photo: false, kind: 'nin', country: undefined });
  // An ID that has run out starts with the kind it was, and that may be changed.
  const ranOut = state('expired', 'verified', 'passport');
  assert.deepEqual(asked(ranOut), { ...all, kind: 'passport', country: 'NG' });
  assert.equal(asked(ranOut, { kind: 'nin' }).kind, 'nin');
  assert.deepEqual(asked(ANOTHER_ID), asked(FRESH));
});

test('a kind the country does not offer is no choice', () => {
  for (const kind of ['bvn', 'voters_card', 'national_id', 'alien_id', '']) assert.equal(asked(FRESH, { kind }).kind, undefined, kind);
  assert.equal(asked(FRESH, { kind: 'refugee_id' }, { from: start(RW) }).kind, 'refugee_id');
});

test('the country is shown for a passport and a licence, and always sent for them', () => {
  const sent = (kind, answers = {}, from = start()) => {
    const filled = { ...emptyAnswers(FRESH), kind, number: 'B 1234-5678', ...answers };
    return identityInput(idQuestions(FRESH, filled, NOTHING_WANTED, from), filled, 'me/id.jpg');
  };
  assert.deepEqual(sent('passport'), { idType: 'passport', idNumber: 'B12345678', photoPath: 'me/id.jpg', issuingCountry: 'NG' });
  assert.equal(sent('drivers_licence', { country: 'GH' }).issuingCountry, 'GH');
  assert.equal(sent('nin', { country: 'GH' }).issuingCountry, undefined);
  // An account without a country yet goes by the pack it reads.
  assert.equal(sent('passport', {}, start(NG, { user: { countryCode: '' } })).issuingCountry, 'NG');
  assert.equal(sent('passport', {}, start(RW)).issuingCountry, 'RW');
  assert.equal(sent('passport', {}, start(NG, { user: { countryCode: 'RW' } })).issuingCountry, 'RW');
});

test('a kind whose pack says so goes without a photo, and without a path', () => {
  const from = start({ ...NG, idTypeDetails: { nin: { needsPhoto: false } } });
  const answers = { ...emptyAnswers(FRESH), kind: 'nin', number: '12345678901' };
  const questions = idQuestions(FRESH, answers, NOTHING_WANTED, from);
  assert.equal(questions.photo, false);
  assert.deepEqual(missingAnswers(en, questions, answers, false, from), {});
  assert.equal(identityInput(questions, answers).photoPath, undefined);
  assert.equal(idQuestions(FRESH, { ...answers, kind: 'passport' }, NOTHING_WANTED, from).photo, true);
});

test('the name and the birth date are asked for only while the switch is on, and then all three', () => {
  const on = start(NG, { featureFlags: { 'kyc.id_details': true } });
  assert.equal(asked(FRESH, {}, { from: on }).details, true);
  assert.equal(asked(state('in_progress', 'not_started', 'nin'), {}, { from: on }).details, false);
  for (const featureFlags of [{}, { 'kyc.id_details': false }]) {
    assert.equal(asked(FRESH, {}, { from: start(NG, { featureFlags }) }).details, false);
  }
  const answers = {
    ...emptyAnswers(FRESH),
    kind: 'nin',
    number: '12345678901',
    firstName: ' Ada ',
    lastName: 'Obi-Eze',
    birthDate: { day: '7', month: '3', year: '1990' },
  };
  const questions = idQuestions(FRESH, answers, NOTHING_WANTED, on);
  assert.deepEqual(missingAnswers(en, questions, answers, true, on), {});
  assert.deepEqual(identityInput(questions, answers, 'me/id.jpg'), {
    idType: 'nin',
    idNumber: '12345678901',
    photoPath: 'me/id.jpg',
    issuingCountry: undefined,
    firstName: 'Ada',
    lastName: 'Obi-Eze',
    dateOfBirth: '1990-03-07',
  });
  // Typed while it was on, and not sent once it is off.
  assert.ok(!('firstName' in identityInput(asked(FRESH, answers), answers, 'me/id.jpg')));

  const empty = { ...answers, firstName: ' ', lastName: '', birthDate: { day: '31', month: '2', year: '1990' } };
  assert.deepEqual(missingAnswers(en, questions, empty, true, on), {
    first_name: 'Type it as printed on your ID.',
    last_name: 'Type it as printed on your ID.',
    date_of_birth: 'There is no such date. Check the day, the month and the year.',
  });
  const said = (birthDate) => missingAnswers(en, questions, { ...answers, birthDate }, true, on).date_of_birth;
  assert.equal(said({ day: '7', month: '', year: '1990' }), 'Enter the day, the month and the year.');
  assert.equal(said({ day: '7', month: '3', year: '90' }), 'Type all four digits of the year.');
});

test('what is missing is said before anything is sent', () => {
  const missing = (answers, hasPicture = true, id = FRESH, from = start()) => {
    const filled = { ...emptyAnswers(id), ...answers };
    return missingAnswers(en, idQuestions(id, filled, NOTHING_WANTED, from), filled, hasPicture, from);
  };
  assert.deepEqual(missing({}, false), {
    id_type: 'Choose your ID',
    id_number: 'Type the number on your ID.',
    photo_path: 'Add a photo of your ID.',
  });
  // The check the website did not have: a NIN of five digits went to an officer.
  for (const number of ['12345', '123456789012', '1234567890A']) {
    assert.deepEqual(missing({ kind: 'nin', number }), {
      id_number: 'A NIN has exactly 11 digits. Check the number and try again.',
    });
  }
  assert.deepEqual(missing({ kind: 'nin', number: ' 1234-567 8901 ' }), {});
  assert.deepEqual(missing({ kind: 'nin', number: ' - ' }), { id_number: 'Type the number on your ID.' });
  assert.deepEqual(missing({ kind: 'passport', number: 'A1' }), {});
  // No length is asked of a number from Rwanda.
  assert.deepEqual(missing({ kind: 'national_id', number: '119978' }, true, FRESH, start(RW)), {});
  assert.deepEqual(missing({}, false, state('in_progress', 'not_started', 'nin')), { photo_path: 'Add a photo of your ID.' });
});

const refusal = (code, details) => new AppError(code, { details });
const filled = { ...emptyAnswers(FRESH), kind: 'passport', number: 'B12345678' };
const shownBy = (error, more = {}) =>
  refusedForm(en, error, {
    asked: idQuestions(FRESH, filled, NOTHING_WANTED, start()),
    answers: filled,
    wanted: NOTHING_WANTED,
    hasPicture: true,
    uploaded: true,
    ...more,
  });

test('a refusal stands at the answer the server names', () => {
  assert.deepEqual(
    IDENTITY_FIELDS.map((field) => [field, shownBy(refusal('ERR_INVALID_ARGUMENT', field))]).map(([field, { problems, failure }]) => [field, problems[field], failure]),
    [
      ['id_type', 'We cannot take this kind of ID. Choose another one.', undefined],
      ['issuing_country', 'Choose the country that issued your ID.', undefined],
      ['id_number', 'We could not take that number. Check the ID type and the number, then try again.', undefined],
      ['first_name', 'Type it as printed on your ID.', undefined],
      ['last_name', 'Type it as printed on your ID.', undefined],
      ['date_of_birth', 'Enter the day, the month and the year.', undefined],
      ['photo_path', 'We could not take that photo. Please take a new one.', undefined],
    ],
  );
  for (const field of IDENTITY_FIELDS) assert.equal(identityFieldOf(refusal('ERR_INVALID_ARGUMENT', field)), field);
  for (const error of [refusal('ERR_INVALID_ARGUMENT'), refusal('ERR_INVALID_ARGUMENT', 'bank_code'), refusal('ERR_NETWORK', 'id_type'), new Error('id_type')]) {
    assert.equal(identityFieldOf(error), undefined);
  }
});

test('what the server asks for after all is asked for from then on', () => {
  for (const field of ['first_name', 'last_name', 'date_of_birth']) {
    const { wanted } = shownBy(refusal('ERR_INVALID_ARGUMENT', field));
    assert.deepEqual(wanted, { photo: false, details: true });
    assert.equal(idQuestions(FRESH, filled, wanted, start()).details, true);
  }
  // Young enough to be refused, and a day there was.
  const answers = { ...filled, birthDate: { day: '1', month: '1', year: '2015' } };
  assert.equal(
    shownBy(refusal('ERR_INVALID_ARGUMENT', 'date_of_birth'), { answers }).problems.date_of_birth,
    'Check the date. You must be 18 or older to be a provider.',
  );

  // Only the number was to be sent, and the photo on file belongs to another kind of ID.
  const id = state('rejected', 'in_review', undefined, 'kycRejectMismatch');
  const numberOnly = idQuestions(id, { ...emptyAnswers(id), kind: 'nin' }, NOTHING_WANTED, start());
  assert.equal(numberOnly.photo, false);
  const told = shownBy(refusal('ERR_INVALID_ARGUMENT', 'photo_path'), { asked: numberOnly, hasPicture: false });
  assert.equal(told.problems.photo_path, 'Add a photo of your ID.');
  assert.equal(idQuestions(id, { ...emptyAnswers(id), kind: 'nin' }, told.wanted, start()).photo, true);
});

test('a picture the server does not have goes up again, and one it turned away does not', () => {
  const gone = shownBy(refusal('ERR_UPLOAD_NOT_FOUND'));
  assert.deepEqual([gone.uploadAgain, gone.dropPicture, gone.failure], [true, false, en.errors.ERR_UPLOAD_NOT_FOUND]);

  // Turned away by the store, before the form was sent at all.
  const refused = shownBy(refusal('ERR_INVALID_ARGUMENT'), { uploaded: false });
  assert.deepEqual([refused.dropPicture, refused.problems.photo_path], [true, t.idPhotoRefused]);
  // With the photo alone it can only be the photo.
  const alone = idQuestions(state('in_progress', 'not_started', 'nin'), filled, NOTHING_WANTED, start());
  assert.equal(shownBy(refusal('ERR_INVALID_ARGUMENT'), { asked: alone }).problems.photo_path, t.idPhotoRefused);
  // A file in another folder, with the rest of the form beside it: the words for any wrong answer.
  const other = shownBy(refusal('ERR_INVALID_ARGUMENT'));
  assert.deepEqual([other.uploadAgain, other.dropPicture, other.failure], [true, false, en.errors.ERR_INVALID_ARGUMENT]);
});

test('everything else is said above the button', () => {
  const failure = (error, more) => {
    const told = shownBy(error, more);
    assert.deepEqual(told.problems, {});
    return told.failure;
  };
  assert.equal(failure(refusal('ERR_RATE_LIMITED')), 'You have sent your ID several times today. Try again tomorrow.');
  // The store takes thirty pictures a day from one person, and says no more than "no".
  assert.equal(failure(refusal('ERR_PERMISSION_DENIED'), { uploaded: false }), t.idTooOften);
  assert.equal(failure(refusal('ERR_PERMISSION_DENIED')), en.errors.ERR_PERMISSION_DENIED);
  assert.equal(
    failure(refusal('ERR_IDENTITY_ALREADY_REGISTERED')),
    'This ID is already linked to another account. If it is yours, contact support.',
  );
  assert.equal(failure(refusal('ERR_NETWORK')), 'No connection. Check your network and try again.');
  assert.equal(failure(new Error('anything')), 'Something went wrong. Please try again.');
  // Asked for a kind this page shows no country for.
  const nin = idQuestions(FRESH, { ...filled, kind: 'nin' }, NOTHING_WANTED, start());
  assert.equal(failure(refusal('ERR_INVALID_ARGUMENT', 'issuing_country'), { asked: nin }), t.idCountryRefused);
});
