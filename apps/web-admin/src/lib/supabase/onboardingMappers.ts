// Row → view mapping for onboarding (admin_onboardings_list, countries) and the business
// profile an officer reads before a decision (admin_business_profile). Pure and import-free at
// runtime (type imports only), so `node --test` can load it.
//
// Registration and tax numbers arrive masked and stay masked: the console never asks for more.

import type {
  BusinessProfile,
  BusinessType,
  OnboardingCountry,
  OnboardingRecord,
} from '@/mocks/types';

type Row = Record<string, unknown>;

const BUSINESS_TYPE_SET: ReadonlySet<string> = new Set([
  'limited_company',
  'public_company',
  'sole_proprietorship',
  'partnership',
  'ngo',
  'government',
  'other',
]);

function text(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value : undefined;
}

function date(value: unknown): Date {
  return new Date(String(value));
}

/** Only beta and live countries can take new accounts; anything else is dropped. */
export function mapOnboardingCountries(rows: readonly Row[]): OnboardingCountry[] {
  const out: OnboardingCountry[] = [];
  for (const row of rows) {
    const status = row['status'];
    if (status !== 'beta' && status !== 'live') continue;
    const code = String(row['code'] ?? '').trim().toUpperCase();
    if (!/^[A-Z]{2}$/.test(code)) continue;
    out.push({ code, name: text(row['name']) ?? code, status });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name));
}

export function mapOnboardingRecord(row: Row): OnboardingRecord {
  const kind = row['account_kind'] === 'business' ? 'business' : 'individual';
  const purpose = row['purpose'] === 'provider' ? 'provider' : 'customer';
  return {
    id: String(row['id']),
    userId: String(row['user_id']),
    displayName: text(row['display_name']) ?? text(row['email']) ?? text(row['phone']) ?? '—',
    email: text(row['email']),
    phone: text(row['phone']),
    accountKind: kind,
    purpose,
    organizationId: text(row['organization_id']),
    legalName: text(row['legal_name']),
    country: String(row['country_code'] ?? '').trim(),
    onboardedByName: text(row['onboarded_by_name']) ?? '—',
    createdAt: date(row['created_at']),
  };
}

export function mapBusinessProfile(json: unknown): BusinessProfile {
  const row = (json !== null && typeof json === 'object' ? json : {}) as Row;
  const type = row['business_type'];
  const owner = (row['owner'] !== null && typeof row['owner'] === 'object' ? row['owner'] : {}) as Row;
  const members = row['members'];
  const memberCount = Array.isArray(members)
    ? members.length
    : typeof members === 'number'
      ? members
      : 0;
  const suspended = row['suspended_until'];
  return {
    organizationId: String(row['organization_id'] ?? ''),
    legalName: String(row['legal_name'] ?? ''),
    country: String(row['country_code'] ?? '').trim(),
    businessType:
      typeof type === 'string' && BUSINESS_TYPE_SET.has(type) ? (type as BusinessType) : undefined,
    registrationMasked: text(row['registration_masked']),
    taxIdMasked: text(row['tax_id_masked']),
    industry: text(row['industry']),
    addressLine: text(row['address_line']),
    city: text(row['city']),
    stateRegion: text(row['state_region']),
    contactEmail: text(row['contact_email']),
    contactPhone: text(row['contact_phone']),
    isCustomer: row['is_customer'] === true,
    isProvider: row['is_provider'] === true,
    verificationStatus: String(row['verification_status'] ?? 'unverified'),
    suspendedUntil:
      suspended === null || suspended === undefined ? undefined : date(suspended),
    createdAt: date(row['created_at']),
    onboardedByAdmin: row['onboarded_by_admin'] === true,
    ownerName: text(owner['display_name']),
    memberCount,
  };
}
