// Unit tests for the onboarding form rules and the onboarding row mappers.
// Run: npm test -w apps/web-admin
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  BUSINESS_TYPES,
  EMPTY_ONBOARDING_FORM,
  normalisePhone,
  validateOnboarding,
} from '../src/lib/onboarding.ts';
import {
  mapBusinessProfile,
  mapOnboardingCountries,
  mapOnboardingRecord,
} from '../src/lib/supabase/onboardingMappers.ts';

const person = { ...EMPTY_ONBOARDING_FORM, country: 'NG', fullName: '  Ada Obi ', email: 'Ada@Example.com ' };
const business = {
  ...person,
  accountKind: 'business',
  purpose: 'provider',
  legalName: 'Ada Logistics Ltd',
  registrationNumber: 'RC 123-456',
  businessType: 'limited_company',
  contactPhone: '+234 803 000 0000',
};

test('an individual with an email becomes a trimmed, lower-cased payload', () => {
  const r = validateOnboarding(person, ['NG', 'RW']);
  assert.equal(r.ok, true);
  assert.deepEqual(r.payload, {
    account_kind: 'individual',
    purpose: 'customer',
    country_code: 'NG',
    full_name: 'Ada Obi',
    email: 'ada@example.com',
  });
});

test('a phone is optional, and it is sent without spaces or dashes', () => {
  const r = validateOnboarding({ ...person, phone: '+234 803-123 4567' }, ['NG']);
  assert.equal(r.ok, true);
  assert.equal(r.payload.phone, '+2348031234567');
});

test('the email is required, because sign-in is by email', () => {
  const r = validateOnboarding({ ...person, email: '', phone: '+2348031234567' }, ['NG']);
  assert.equal(r.ok, false);
  assert.equal(r.errors.email, 'contactRequired');
  assert.equal(r.errors.phone, undefined);
});

test('a phone must be E.164 with the plus sign', () => {
  for (const phone of ['08031234567', '+12', '+1234567890123456', '+234abc']) {
    const r = validateOnboarding({ ...person, phone }, ['NG']);
    assert.equal(r.ok, false, phone);
    assert.equal(r.errors.phone, 'invalid', phone);
  }
  assert.equal(normalisePhone(' +44 20-7946 0000 '), '+442079460000');
});

test('a bad email, a missing name and a country outside the scope are each named', () => {
  const r = validateOnboarding({ ...person, email: 'not-an-email', fullName: ' ', country: 'KE' }, ['NG', 'RW']);
  assert.equal(r.ok, false);
  assert.deepEqual(r.errors, { country: 'notInScope', fullName: 'required', email: 'invalid' });
  const none = validateOnboarding({ ...person, country: '' }, ['NG']);
  assert.equal(none.errors.country, 'required');
});

test('a business carries its details; empty optional fields are left out', () => {
  const r = validateOnboarding(business, ['NG']);
  assert.equal(r.ok, true);
  assert.deepEqual(r.payload, {
    account_kind: 'business',
    purpose: 'provider',
    country_code: 'NG',
    full_name: 'Ada Obi',
    email: 'ada@example.com',
    legal_name: 'Ada Logistics Ltd',
    registration_number: 'RC 123-456',
    business_type: 'limited_company',
    contact_phone: '+2348030000000',
  });
});

test('a business needs a legal name, a registration number and a known type', () => {
  const r = validateOnboarding({ ...business, legalName: 'A', registrationNumber: '1-2', businessType: '' }, ['NG']);
  assert.equal(r.ok, false);
  assert.equal(r.errors.legalName, 'tooShort');
  assert.equal(r.errors.registrationNumber, 'tooShort');
  assert.equal(r.errors.businessType, 'required');
  const bogus = validateOnboarding({ ...business, businessType: 'llc' }, ['NG']);
  assert.equal(bogus.errors.businessType, 'invalid');
});

test('business limits match register_business', () => {
  const r = validateOnboarding(
    {
      ...business,
      registrationNumber: 'X'.repeat(41),
      taxId: '12',
      addressLine: 'a'.repeat(201),
      city: 'c'.repeat(81),
      contactEmail: 'nope',
      contactPhone: '0803',
    },
    ['NG'],
  );
  assert.equal(r.ok, false);
  assert.deepEqual(r.errors, {
    registrationNumber: 'tooLong',
    taxId: 'tooShort',
    addressLine: 'tooLong',
    city: 'tooLong',
    contactEmail: 'invalid',
    contactPhone: 'invalid',
  });
});

test('individual forms ignore business fields entirely', () => {
  const r = validateOnboarding({ ...person, legalName: 'x', registrationNumber: '1' }, ['NG']);
  assert.equal(r.ok, true);
  assert.equal('legal_name' in r.payload, false);
});

test('the business types are the seven in public.business_type', () => {
  assert.deepEqual([...BUSINESS_TYPES], [
    'limited_company', 'public_company', 'sole_proprietorship', 'partnership', 'ngo', 'government', 'other',
  ]);
});

test('only beta and live countries are offered, by name', () => {
  const rows = [
    { code: 'RW', name: 'Rwanda', status: 'live' },
    { code: 'NG', name: 'Nigeria', status: 'beta' },
    { code: 'KE', name: 'Kenya', status: 'disabled' },
    { code: 'bad', name: 'Bad', status: 'live' },
  ];
  assert.deepEqual(mapOnboardingCountries(rows), [
    { code: 'NG', name: 'Nigeria', status: 'beta' },
    { code: 'RW', name: 'Rwanda', status: 'live' },
  ]);
});

test('an onboarding row maps, char(2) padding and nulls included', () => {
  // admin_onboardings_list sends the phone masked (OD-79), and it is shown as it came.
  const r = mapOnboardingRecord({
    id: 'a', user_id: 'u', display_name: null, email: null, phone: '+250•••••0000',
    account_kind: 'business', purpose: 'provider', organization_id: 'o', legal_name: 'Kigali Movers',
    country_code: 'RW', onboarded_by_name: 'Ngozi', created_at: '2026-12-10T10:00:00Z',
  });
  assert.equal(r.displayName, '+250•••••0000');
  assert.equal(r.phone, '+250•••••0000');
  assert.equal(r.accountKind, 'business');
  assert.equal(r.organizationId, 'o');
  assert.equal(r.email, undefined);
  assert.equal(r.createdAt.toISOString(), '2026-12-10T10:00:00.000Z');
});

test('the business profile keeps identifiers masked and counts members', () => {
  const p = mapBusinessProfile({
    organization_id: 'o', legal_name: 'Kigali Movers', country_code: 'RW', business_type: 'partnership',
    registration_masked: '•••456', tax_id_masked: null, industry: 'Moving', address_line: null,
    city: 'Kigali', state_region: null, contact_email: 'a@b.rw', contact_phone: '+250788000000',
    is_customer: false, is_provider: true, verification_status: 'pending', suspended_until: null,
    created_at: '2026-12-10T10:00:00Z', onboarded_by_admin: true,
    owner: { user_id: 'u', display_name: 'Jean' }, members: 3,
  });
  assert.equal(p.businessType, 'partnership');
  assert.equal(p.registrationMasked, '•••456');
  assert.equal(p.taxIdMasked, undefined);
  assert.equal(p.isProvider, true);
  assert.equal(p.ownerName, 'Jean');
  assert.equal(p.memberCount, 3);
  assert.equal(p.onboardedByAdmin, true);
  assert.equal(p.suspendedUntil, undefined);
  const empty = mapBusinessProfile({ owner: null, business_type: 'weird', members: null });
  assert.equal(empty.businessType, undefined);
  assert.equal(empty.memberCount, 0);
});
