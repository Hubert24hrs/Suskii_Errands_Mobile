// The onboarding form's rules, checked before anything is sent: the same limits the
// admin-onboard Edge Function and register_business enforce (20261210170100), so a mistake is
// pointed at its field instead of coming back as a bare ERR_INVALID_ARGUMENT. The server still
// decides. Pure and import-free at runtime (type imports only), so `node --test` can load it.

import type {
  BusinessType,
  OnboardingAccountKind,
  OnboardingPayload,
  OnboardingPurpose,
} from '../mocks/types';

/** public.business_type, in the order the form lists them. */
export const BUSINESS_TYPES: readonly BusinessType[] = [
  'limited_company',
  'public_company',
  'sole_proprietorship',
  'partnership',
  'ngo',
  'government',
  'other',
];

export interface OnboardingForm {
  accountKind: OnboardingAccountKind;
  purpose: OnboardingPurpose;
  country: string;
  fullName: string;
  email: string;
  phone: string;
  legalName: string;
  registrationNumber: string;
  businessType: BusinessType | '';
  taxId: string;
  industry: string;
  addressLine: string;
  city: string;
  stateRegion: string;
  contactEmail: string;
  contactPhone: string;
}

export type OnboardingField = Exclude<keyof OnboardingForm, 'accountKind' | 'purpose'>;

export type OnboardingFieldError =
  | 'required'
  | 'invalid'
  | 'tooShort'
  | 'tooLong'
  | 'notInScope'
  /** Neither an email nor a phone number: the person would have no way to sign in. */
  | 'contactRequired';

export type OnboardingValidation =
  | { ok: true; payload: OnboardingPayload }
  | { ok: false; errors: Partial<Record<OnboardingField, OnboardingFieldError>> };

export const EMPTY_ONBOARDING_FORM: OnboardingForm = {
  accountKind: 'individual',
  purpose: 'customer',
  country: '',
  fullName: '',
  email: '',
  phone: '',
  legalName: '',
  registrationNumber: '',
  businessType: '',
  taxId: '',
  industry: '',
  addressLine: '',
  city: '',
  stateRegion: '',
  contactEmail: '',
  contactPhone: '',
};

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const E164 = /^\+[0-9]{7,15}$/;

/** A phone number as the server stores it: spaces and dashes dropped. */
export function normalisePhone(value: string): string {
  return value.trim().replace(/[\s-]/g, '');
}

/** Registration numbers are compared without spaces, dots or dashes (register_business). */
function registrationCore(value: string): string {
  return value.replace(/[\s./-]/g, '');
}

/**
 * Validates the form for a country this admin may use. `allowedCountries` is already scoped:
 * every beta or live country for a super admin, the country_scope for a country admin.
 */
export function validateOnboarding(
  form: OnboardingForm,
  allowedCountries: readonly string[],
): OnboardingValidation {
  const errors: Partial<Record<OnboardingField, OnboardingFieldError>> = {};

  const country = form.country.trim().toUpperCase();
  if (country === '') errors.country = 'required';
  else if (!allowedCountries.map((c) => c.toUpperCase()).includes(country)) {
    errors.country = 'notInScope';
  }

  const fullName = form.fullName.trim();
  if (fullName === '') errors.fullName = 'required';
  else if (fullName.length < 2) errors.fullName = 'tooShort';
  else if (fullName.length > 80) errors.fullName = 'tooLong';

  const email = form.email.trim().toLowerCase();
  const phone = normalisePhone(form.phone);
  // Sign-in is email and password (since 1.5.0), so the email is required; the phone is optional.
  if (email === '') errors.email = 'contactRequired';
  else if (email.length > 254 || !EMAIL.test(email)) errors.email = 'invalid';
  if (phone !== '' && !E164.test(phone)) errors.phone = 'invalid';

  const payload: OnboardingPayload = {
    account_kind: form.accountKind,
    purpose: form.purpose,
    country_code: country,
    full_name: fullName,
    ...(email !== '' ? { email } : {}),
    ...(phone !== '' ? { phone } : {}),
  };

  if (form.accountKind === 'business') {
    const legalName = form.legalName.trim();
    if (legalName === '') errors.legalName = 'required';
    else if (legalName.length < 2) errors.legalName = 'tooShort';
    else if (legalName.length > 160) errors.legalName = 'tooLong';

    const registration = form.registrationNumber.trim();
    const core = registrationCore(registration);
    if (registration === '') errors.registrationNumber = 'required';
    else if (core.length < 3) errors.registrationNumber = 'tooShort';
    else if (registration.length > 40) errors.registrationNumber = 'tooLong';

    if (form.businessType === '') errors.businessType = 'required';
    else if (!BUSINESS_TYPES.includes(form.businessType)) errors.businessType = 'invalid';

    const taxId = form.taxId.trim();
    if (taxId !== '' && registrationCore(taxId).length < 3) errors.taxId = 'tooShort';
    else if (taxId.length > 40) errors.taxId = 'tooLong';

    const limits: Array<[OnboardingField, string, number]> = [
      ['industry', form.industry.trim(), 80],
      ['addressLine', form.addressLine.trim(), 200],
      ['city', form.city.trim(), 80],
      ['stateRegion', form.stateRegion.trim(), 80],
    ];
    for (const [field, value, max] of limits) {
      if (value.length > max) errors[field] = 'tooLong';
    }

    const contactEmail = form.contactEmail.trim().toLowerCase();
    if (contactEmail !== '' && (contactEmail.length > 254 || !EMAIL.test(contactEmail))) {
      errors.contactEmail = 'invalid';
    }
    const contactPhone = normalisePhone(form.contactPhone);
    if (contactPhone !== '' && !E164.test(contactPhone)) errors.contactPhone = 'invalid';

    const optional = (value: string) => (value === '' ? undefined : value);
    Object.assign(payload, {
      legal_name: legalName,
      registration_number: registration,
      business_type: form.businessType || undefined,
      tax_id: optional(taxId),
      industry: optional(form.industry.trim()),
      address_line: optional(form.addressLine.trim()),
      city: optional(form.city.trim()),
      state_region: optional(form.stateRegion.trim()),
      contact_email: optional(contactEmail),
      contact_phone: optional(contactPhone),
    });
    for (const key of Object.keys(payload) as Array<keyof OnboardingPayload>) {
      if (payload[key] === undefined) delete payload[key];
    }
  }

  if (Object.keys(errors).length > 0) return { ok: false, errors };
  return { ok: true, payload };
}
