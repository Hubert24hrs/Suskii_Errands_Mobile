// What people read about their ID on the website: the words of the app, and the same ones for the same
// thing everywhere (src/lib/idWords.ts, src/lib/notices.ts).
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { appTexts, serverFunction } from './support/app.mjs';
import './support/site.mjs';

const { default: en } = await import('../src/lib/i18n/en.ts');
const { idActionLabel, idFormIntro, idRefusal, idStageBody, idStageLabel } = await import('../src/lib/idWords.ts');
const { idStateOf } = await import('../src/lib/idState.ts');
const { noticeWords } = await import('../src/lib/notices.ts');

const { kyc } = en.provider;

test('the texts of the ID form are the ones of the app', () => {
  assert.ok(Object.keys(kyc.id).length > 70);
  for (const [key, text] of Object.entries(kyc.id)) assert.equal(text, appTexts[key], key);
});

test('and so are the other words about an ID', () => {
  const same = {
    kycChecklistIntro: kyc.intro,
    kycNextStep: kyc.next,
    kycWaitingBody: kyc.waiting,
    providerVerifyReminderTitle: kyc.reminderTitle,
    providerVerifyReminderBody: kyc.reminderBody,
    providerVerifyReminderAction: kyc.reminderAction,
    providerSkipForNow: kyc.skip,
    actionContinue: kyc.continue,
    kycStatusNotStarted: kyc.overall.not_started,
    verificationPending: kyc.overall.in_review,
    verificationVerified: kyc.overall.verified,
    verificationRejected: kyc.overall.rejected,
    verificationExpired: kyc.overall.expired,
    idNin: kyc.idTypes.nin,
    idBvn: kyc.idTypes.bvn,
    idVotersCard: kyc.idTypes.voters_card,
    idDriversLicence: kyc.idTypes.drivers_licence,
    idPassport: kyc.idTypes.passport,
    idNationalId: kyc.idTypes.national_id,
    idGhanaCard: kyc.idTypes.ghana_card,
    idSaId: kyc.idTypes.sa_id,
    idResidentId: kyc.idTypes.resident_id,
    idRefugeeId: kyc.idTypes.refugee_id,
    verifiedBadge: en.offers.verifiedBadge,
    verifiedBadgeMeaning: en.offers.verifiedBadgeMeaning,
    detailProviderLabel: en.requests.detail.provider,
    verifyConsentBody: en.verify.consentBody,
    faceCheckUnavailableTitle: en.verify.unavailableTitle,
    faceCheckUnavailableBody: en.verify.unavailableBody,
    ...kyc.refused,
  };
  for (const [key, text] of Object.entries(same)) assert.equal(text, appTexts[key], key);
  // The customer's own check shows the same card under the same name.
  assert.equal(en.verify.idTypes.nin, kyc.idTypes.nin);
});

const state = (number, photo, more = {}) =>
  idStateOf({
    number: { kind: 'government_id', status: number, idType: 'nin', rejectionReasonKey: more.number },
    photo: { kind: 'id_document_capture', status: photo, rejectionReasonKey: more.photo },
  });

test('Pending, Verified and Rejected, and before them what is missing', () => {
  const read = (id) => [idStageLabel(en, id.stage), idStageBody(en, id), idActionLabel(en, id.stage)];
  assert.deepEqual(read(idStateOf({})), ['Not started', 'Choose your ID, type its number and add a photo of it.', 'Add your ID']);
  assert.deepEqual(read(state('in_progress', 'not_started')), [
    'Your photo is missing',
    'We have your number. Only the photo of your ID is missing.',
    'Add your photo',
  ]);
  assert.deepEqual(read(idStateOf({ photo: { status: 'in_review' } })), [
    'Your ID number is missing',
    'We have your photo. Only the number on your ID is missing.',
    'Add your ID number',
  ]);
  assert.deepEqual(read(state('in_review', 'in_review')), [
    'Pending',
    'We have your ID. We tell you here and in the app when somebody has looked at it.',
    undefined,
  ]);
  assert.deepEqual(read(state('verified', 'verified')), ['Verified', 'Suskii has checked your ID.', undefined]);
  assert.deepEqual(read(state('in_review', 'rejected', { photo: 'kycRejectDocUnreadable' })), [
    'Rejected',
    'We could not read your document. Upload a clearer photo.',
    'Send again',
  ]);
  assert.deepEqual(read(state('expired', 'verified')), ['Expired', 'Your ID has expired. Send a current one.', 'Send again']);
});

test('a refusal says why, both reasons where there are two, and never speaks of a step', () => {
  const both = (number, photo) => idRefusal(en, state('rejected', 'rejected', { number, photo }));
  assert.equal(
    both('kycRejectMismatch', 'kycRejectDocUnreadable'),
    `${kyc.refused.kycRejectMismatch}\n${kyc.refused.kycRejectDocUnreadable}`,
  );
  assert.equal(both('kycRejectDocExpired', 'kycRejectDocExpired'), kyc.refused.kycRejectDocExpired);
  for (const other of ['kycRejectOther', 'kycRejectSomethingNew', undefined]) {
    assert.equal(idRefusal(en, state('verified', 'rejected', { photo: other })), 'Your ID was not approved. Contact support for details.');
  }
  // Only the half that was refused.
  assert.equal(idRefusal(en, state('rejected', 'verified', { number: 'kycRejectMismatch', photo: 'kycRejectDocExpired' })), kyc.refused.kycRejectMismatch);
});

test('the form says which half stays, and only where it really does', () => {
  assert.deepEqual(idFormIntro(en, idStateOf({})), {});
  assert.deepEqual(idFormIntro(en, state('in_progress', 'not_started')), { keeps: kyc.id.idPhotoMissingBody });
  assert.deepEqual(idFormIntro(en, state('rejected', 'in_review', { number: 'kycRejectMismatch' })), {
    keeps: 'Only your ID number was not accepted. We keep the photo you sent.',
    why: kyc.refused.kycRejectMismatch,
  });
  assert.equal(idFormIntro(en, state('rejected', 'in_review', { number: 'kycRejectDocUnreadable' })).keeps, undefined);
  assert.equal(
    idFormIntro(en, state('verified', 'rejected', { photo: 'kycRejectMismatch' })).keeps,
    'Only your photo was not accepted. We keep the number you sent.',
  );
  assert.deepEqual(idFormIntro(en, state('expired', 'verified')), { why: kyc.id.idExpiredBody });
});

test('every notice about an ID has words, by the keys the server sends', () => {
  const sent = ['decide_kyc_step', 'reopen_kyc_step'].flatMap((name) => serverFunction(`public.${name}`).match(/notifKyc\w+/g) ?? []);
  assert.ok(sent.length >= 6);
  for (const key of sent) {
    assert.ok(key in en.notices, key);
    assert.equal(en.notices[key], appTexts[key], key);
  }
  assert.deepEqual(noticeWords(en, 'notifKycRejectedTitle'), {
    title: 'Your ID was not accepted',
    body: 'See the reason and send it again.',
  });
  assert.deepEqual(noticeWords(en, 'notifKycApprovedTitle'), {
    title: 'Your ID is verified',
    body: 'You can now take errands near you.',
  });
  for (const other of ['notifPaymentTitle', '', undefined]) assert.equal(noticeWords(en, other), undefined);
});

test('Ask Suskii names what stands on the page, and the way there', async () => {
  const { FACTS } = await import('../../../supabase/functions/concierge/knowledge.ts');
  const fact = (start) => FACTS.find((f) => f.s.startsWith(start))?.s ?? assert.fail(`no fact starts with "${start}"`);
  const says = (start, keys) => {
    for (const key of keys) assert.ok(fact(start).includes(appTexts[key]), `"${appTexts[key]}" (${key}): ${fact(start)}`);
  };
  const way = 'To get verified as a provider,';
  // The names of an installed app's two tiles are still here, for a country that asks for one half alone.
  says(way, ['providerStatusLabel', 'idTitle', 'idSend', 'kycStepGovernmentId', 'kycStepIdDocumentCapture']);
  assert.ok(fact(way).includes(`${en.provider.nav.verification} under ${en.provider.switchToProvider}`), fact(way));
  says('If you sent only the number of your ID', ['idPhotoMissing', 'idNumberMissing']);
  says('If another country issued', ['idIssuedByChange', 'idCountryTitle']);
  says('Your provider status, in your Profile,', [
    'providerStatusNotRegistered',
    'kycStatusNotStarted',
    'idPhotoMissing',
    'idNumberMissing',
    'providerStatusPendingVerification',
    'providerStatusPendingApproval',
    'providerStatusApproved',
    'providerStatusRejected',
    'verificationExpired',
    'providerStatusSuspended',
  ]);
  says('On your verification page, Pending', ['verificationPending', 'verificationVerified', 'verificationRejected']);
  says('If your ID was refused', ['verificationRejected', 'idUseAnother']);
  says('If your approved ID has expired', ['supportTitle']);
  says('The green badge Verified', ['verifiedBadge']);
  // No page has this button any more, so a fact may only say what to do where it is still there.
  assert.ok(!Object.values(appTexts).includes('Submit for review'));
  assert.ok(!JSON.stringify(en).includes('Submit for review'));
});
