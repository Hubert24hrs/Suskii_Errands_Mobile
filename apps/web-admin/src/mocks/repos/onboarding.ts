// Onboarding: the admin-onboard Edge Function and admin_onboardings_list, simulated. Same
// refusals as the server — a country outside the admin's scope, an email or phone already in
// use, a registration number another business holds — and a business lands in the directory
// and the verification queue, where somebody still has to approve it.

import { AppError, ErrorCodes } from '../errors';
import type {
  OnboardingCountry,
  OnboardingPayload,
  OnboardingRecord,
  OnboardingResult,
} from '../types';
import { MockRepo } from './base';
import { maskIdentifier } from './verification';

function registrationCore(value: string): string {
  return value.replace(/[\s./-]/g, '').toUpperCase();
}

export class MockOnboardingRepository extends MockRepo {
  async listCountries(): Promise<OnboardingCountry[]> {
    await this.gate();
    this.requirePermission('onboarding.read');
    return [...this.db.onboardingCountries].sort((a, b) => a.name.localeCompare(b.name));
  }

  async onboard(payload: OnboardingPayload, idempotencyKey: string): Promise<OnboardingResult> {
    await this.gate();
    const admin = this.requirePermission('onboarding.create');
    return this.idempotent('onboarding.create', idempotencyKey, JSON.stringify(payload), () => {
      const country = payload.country_code.toUpperCase();
      if (!this.db.onboardingCountries.some((c) => c.code === country)) {
        throw new AppError(ErrorCodes.countryNotSupported);
      }
      if (!this.inScope(admin, country)) throw new AppError(ErrorCodes.permissionDenied);
      if (!payload.full_name.trim() || (!payload.email && !payload.phone)) {
        throw new AppError(ErrorCodes.invalidArgument);
      }

      const email = payload.email?.toLowerCase();
      const taken = Object.values(this.db.onboardings).some(
        (o) =>
          (email !== undefined && o.email?.toLowerCase() === email) ||
          (payload.phone !== undefined && o.phone === payload.phone),
      ) || Object.values(this.db.users).some((u) => payload.phone !== undefined && u.phone === payload.phone);
      if (taken) throw new AppError(ErrorCodes.accountExists);

      const now = this.now();
      const userId = `mu-${globalThis.crypto.randomUUID().slice(0, 8)}`;
      let organizationId: string | null = null;

      if (payload.account_kind === 'business') {
        const reg = payload.registration_number ?? '';
        const clash = Object.values(this.db.businesses).some(
          (b) => b.country === country && registrationCore(b.registrationNumber) === registrationCore(reg),
        );
        if (clash) throw new AppError(ErrorCodes.organizationAlreadyRegistered);
        organizationId = `mb-${globalThis.crypto.randomUUID().slice(0, 8)}`;
        const legalName = payload.legal_name ?? payload.full_name;
        this.db.businesses[organizationId] = {
          id: organizationId,
          name: legalName,
          registrationNumber: reg,
          country,
          status: 'active',
          verificationStatus: 'pending',
          providerIds: [],
          joinedAt: now,
        };
        this.db.businessProfiles[organizationId] = {
          organizationId,
          legalName,
          country,
          businessType: payload.business_type,
          registrationMasked: maskIdentifier(reg),
          taxIdMasked: payload.tax_id ? maskIdentifier(payload.tax_id) : undefined,
          industry: payload.industry,
          addressLine: payload.address_line,
          city: payload.city,
          stateRegion: payload.state_region,
          contactEmail: payload.contact_email,
          contactPhone: payload.contact_phone,
          isCustomer: payload.purpose === 'customer',
          isProvider: payload.purpose === 'provider',
          verificationStatus: 'pending',
          createdAt: now,
          onboardedByAdmin: true,
          ownerName: payload.full_name,
          memberCount: 1,
        };
        const queueId = `vq-${globalThis.crypto.randomUUID().slice(0, 8)}`;
        this.db.verificationQueue[queueId] = {
          id: queueId,
          kind: 'business_document',
          subjectType: 'business',
          subjectId: organizationId,
          subjectName: legalName,
          country,
          submittedAt: now,
          status: 'in_review',
          priority: 'normal',
        };
      } else if (payload.purpose === 'provider') {
        this.db.providers[userId] = {
          id: userId,
          name: payload.full_name,
          phone: payload.phone,
          country,
          status: 'active',
          trustLevel: 'new',
          verificationStatus: 'unverified',
          joinedAt: now,
        };
      } else {
        this.db.users[userId] = {
          id: userId,
          name: payload.full_name,
          phone: payload.phone,
          country,
          status: 'active',
          trustLevel: 'new',
          verificationStatus: 'unverified',
          joinedAt: now,
        };
      }

      const record: OnboardingRecord = {
        id: `ob-${globalThis.crypto.randomUUID().slice(0, 8)}`,
        userId,
        displayName: payload.full_name,
        email,
        phone: payload.phone,
        accountKind: payload.account_kind,
        purpose: payload.purpose,
        organizationId: organizationId ?? undefined,
        legalName: payload.legal_name,
        country,
        onboardedByName: admin.name,
        createdAt: now,
      };
      this.db.onboardings[record.id] = record;
      this.audit(
        'onboarding.create',
        organizationId ? `business/${organizationId}` : `user/${userId}`,
        `${payload.account_kind} ${payload.purpose} in ${country}`,
      );
      return { userId, organizationId };
    });
  }

  async listRecent(limit = 50): Promise<OnboardingRecord[]> {
    await this.gate();
    const admin = this.requirePermission('onboarding.read');
    return Object.values(this.db.onboardings)
      .filter((o) => this.inScope(admin, o.country))
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .slice(0, limit);
  }
}
