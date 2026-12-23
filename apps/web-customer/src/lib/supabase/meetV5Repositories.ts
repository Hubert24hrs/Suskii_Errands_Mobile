// Suskii Meet v5 account controls over Supabase (design §7.1, OD-39). The
// website reads the state, the caller's own profile summary and blocked list,
// and changes visibility, pause, privacy, deletion and unblocking. It also
// takes the date of birth that hosting and joining a meet-up need. Every call
// is a function; mirrors the same methods in
// packages/suskii_data/lib/src/supabase/supabase_meet_repositories.dart.

import type {
  MeetBlockedProfile,
  MeetEligibility,
  MeetEntitlements,
  MeetMyProfile,
  MeetPrivacy,
  MeetProfileStatus,
  MeetProfileSummary,
  MeetState,
} from '@/mocks/types';

import type { Row, SupabaseGateway } from './gateway';

function object(value: unknown): Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as Row) : {};
}

const STATUSES: readonly MeetProfileStatus[] = ['draft', 'pending_review', 'active', 'removed'];
const ELIGIBILITIES: readonly MeetEligibility[] = ['none', 'eligible', 'refused', 'unavailable'];

function summary(row: Row): MeetProfileSummary {
  const status = row['status'] as MeetProfileStatus;
  return {
    id: row['id'] as string,
    status: STATUSES.includes(status) ? status : 'removed',
    discoverable: row['discoverable'] === true,
    paused: row['paused'] === true,
    verified: row['verified'] === true,
  };
}

export function meetStateFromWire(value: unknown): MeetState {
  const row = object(value);
  const eligibility = row['eligibility'] as MeetEligibility;
  const guidelines = object(row['guidelines']);
  const profile = row['profile'];
  return {
    v5: row['v5'] === true,
    eligibility: ELIGIBILITIES.includes(eligibility) ? eligibility : undefined,
    guidelines:
      typeof guidelines['required_version'] === 'number'
        ? {
            requiredVersion: guidelines['required_version'],
            url: (guidelines['url'] as string | null) ?? undefined,
          }
        : undefined,
    profile: profile ? summary(object(profile)) : undefined,
    suspended: row['suspension'] !== null && row['suspension'] !== undefined,
  };
}

function privacyFromWire(value: unknown): MeetPrivacy {
  const row = object(value);
  return {
    hideFromErrandContacts: row['hide_from_errand_contacts'] !== false,
    showGender: row['show_gender'] === true,
    readReceipts: row['read_receipts'] !== false,
  };
}

export class SupabaseMeetAccessRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /** Works with Meet off: `{v5: false}` means today's meet-ups page. */
  async getState(): Promise<MeetState> {
    return meetStateFromWire(await this.gateway.rpc('meet_get_state'));
  }

  /** `birthDate` is the day itself, YYYY-MM-DD: no time and no time zone comes near it. */
  async checkIn(
    birthDate: string,
    guidelinesVersion: number,
    idempotencyKey: string,
  ): Promise<MeetEligibility> {
    const status = object(
      await this.gateway.rpc('meet_check_in', {
        p_idempotency_key: idempotencyKey,
        p_birth_date: birthDate,
        p_guidelines_version: guidelinesVersion,
      }),
    )['status'] as MeetEligibility;
    return ELIGIBILITIES.includes(status) ? status : 'unavailable';
  }
}

export class SupabaseMeetProfileRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getMyProfile(): Promise<MeetMyProfile> {
    const row = object(await this.gateway.rpc('meet_get_my_profile'));
    const profile = row['profile'] ? object(row['profile']) : undefined;
    const photos = Array.isArray(row['photos']) ? (row['photos'] as Row[]) : [];
    return {
      profile: profile
        ? { ...summary(profile), firstName: (profile['first_name'] as string | null) ?? undefined }
        : undefined,
      approvedPhotos: photos.filter((p) => p['status'] === 'approved').length,
      privacy: privacyFromWire(row['privacy']),
    };
  }

  async setDiscoverable(discoverable: boolean, idempotencyKey: string): Promise<void> {
    await this.gateway.rpc('meet_set_discoverable', {
      p_idempotency_key: idempotencyKey,
      p_discoverable: discoverable,
    });
  }

  async setPaused(paused: boolean, idempotencyKey: string): Promise<void> {
    await this.gateway.rpc('meet_pause', {
      p_idempotency_key: idempotencyKey,
      p_paused: paused,
    });
  }

  async setPrivacy(privacy: MeetPrivacy, idempotencyKey: string): Promise<MeetPrivacy> {
    return privacyFromWire(
      await this.gateway.rpc('meet_set_privacy', {
        p_idempotency_key: idempotencyKey,
        p_settings: {
          hide_from_errand_contacts: privacy.hideFromErrandContacts,
          show_gender: privacy.showGender,
          read_receipts: privacy.readReceipts,
        },
      }),
    );
  }

  async deleteMeetProfile(idempotencyKey: string): Promise<void> {
    await this.gateway.rpc('meet_delete_profile', { p_idempotency_key: idempotencyKey });
  }
}

export class SupabaseMeetSubscriptionRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getMyEntitlements(): Promise<MeetEntitlements> {
    const { subscriptions } = object(await this.gateway.rpc('my_meet_entitlements'));
    // One that was cancelled runs to its end without another charge.
    const renewing = (Array.isArray(subscriptions) ? (subscriptions as Row[]) : []).find((s) =>
      Boolean(s['will_renew'] ?? s['active']),
    );
    return renewing ? { renewing: { store: (renewing['store'] as string | null) ?? undefined } } : {};
  }
}

export class SupabaseMeetSafetyRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async blockedProfiles(): Promise<MeetBlockedProfile[]> {
    const rows = await this.gateway.rpc('meet_blocked_profiles');
    return (Array.isArray(rows) ? (rows as Row[]) : []).map((row) => ({
      profileId: row['profile_id'] as string,
      firstName: (row['first_name'] as string | null) ?? undefined,
      blockedAt: row['blocked_at'] as string,
    }));
  }

  /** A match is never restored by an unblock. */
  async unblock(profileId: string, idempotencyKey: string): Promise<void> {
    await this.gateway.rpc('meet_unblock', {
      p_idempotency_key: idempotencyKey,
      p_profile_id: profileId,
    });
  }
}
