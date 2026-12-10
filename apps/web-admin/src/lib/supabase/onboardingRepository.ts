// Onboarding: an admin opens an account for a person or a business (owner brief 2026-12-10).
// The account itself is made by the admin-onboard Edge Function, because only the Auth admin
// API can create a sign-in; the function authorises the caller (super admin, or a country
// admin for that country, at aal2) and finishes the profile and the business in the database.
//
// The function takes no idempotency key: a retry after a success it never heard about comes
// back as ERR_ACCOUNT_EXISTS, which is the truth, and the list below shows the account.

import type {
  OnboardingCountry,
  OnboardingPayload,
  OnboardingRecord,
  OnboardingResult,
} from '@/mocks/types';

import { SupabaseAdminRepo } from './base';
import { mapOnboardingCountries, mapOnboardingRecord } from './onboardingMappers';

export class SupabaseOnboardingRepository extends SupabaseAdminRepo {
  /** Every beta or live country; the screen narrows it to the admin's own scope. */
  async listCountries(): Promise<OnboardingCountry[]> {
    return mapOnboardingCountries(
      await this.gw.selectList('countries', 'code, name, status', { orderBy: 'code' }),
    );
  }

  async onboard(payload: OnboardingPayload, _idempotencyKey: string): Promise<OnboardingResult> {
    const response = await this.gw.invoke('admin-onboard', { ...payload });
    const org = response['organization_id'];
    return {
      userId: String(response['user_id']),
      organizationId: org === null || org === undefined ? null : String(org),
    };
  }

  async listRecent(limit = 50): Promise<OnboardingRecord[]> {
    return (await this.gw.rpcRows('admin_onboardings_list', { p_limit: limit })).map(
      mapOnboardingRecord,
    );
  }
}
