// Suskii Meet v5 account controls on the mock backend. Meet is off, as in the
// app's mock, so /meet is the meet-ups page; `mockBehavior.meetOn` turns it on.

import type {
  MeetBlockedProfile,
  MeetEntitlements,
  MeetMyProfile,
  MeetPrivacy,
  MeetState,
} from '../types';
import { MockRepo } from './base';

export const meetV5Mock = {
  hasProfile: true,
  discoverable: true,
  paused: false,
  privacy: { hideFromErrandContacts: true, showGender: false, readReceipts: true } as MeetPrivacy,
  blocked: [
    { profileId: 'meet-p-femi', firstName: 'Femi', blockedAt: '2026-11-20T10:00:00Z' },
  ] as MeetBlockedProfile[],
};

export class MockMeetAccessRepository extends MockRepo {
  async getState(): Promise<MeetState> {
    await this.gate();
    if (!this.behavior.meetOn) return { v5: false, suspended: false };
    return {
      v5: true,
      eligibility: 'eligible',
      profile: meetV5Mock.hasProfile
        ? {
            id: 'meet-p-ada',
            status: 'active',
            discoverable: meetV5Mock.discoverable,
            paused: meetV5Mock.paused,
            verified: false,
          }
        : undefined,
      suspended: false,
    };
  }
}

export class MockMeetProfileRepository extends MockRepo {
  async getMyProfile(): Promise<MeetMyProfile> {
    await this.gate();
    return {
      profile: meetV5Mock.hasProfile
        ? {
            id: 'meet-p-ada',
            status: 'active',
            discoverable: meetV5Mock.discoverable,
            paused: meetV5Mock.paused,
            verified: false,
            firstName: 'Ada',
          }
        : undefined,
      approvedPhotos: meetV5Mock.hasProfile ? 2 : 0,
      privacy: { ...meetV5Mock.privacy },
    };
  }

  setDiscoverable(discoverable: boolean, key: string): Promise<void> {
    return this.idempotent('meet_set_discoverable', key, String(discoverable), async () => {
      await this.gate();
      meetV5Mock.discoverable = discoverable;
    });
  }

  setPaused(paused: boolean, key: string): Promise<void> {
    return this.idempotent('meet_pause', key, String(paused), async () => {
      await this.gate();
      meetV5Mock.paused = paused;
    });
  }

  setPrivacy(privacy: MeetPrivacy, key: string): Promise<MeetPrivacy> {
    return this.idempotent('meet_set_privacy', key, JSON.stringify(privacy), async () => {
      await this.gate();
      meetV5Mock.privacy = { ...privacy };
      return { ...privacy };
    });
  }

  deleteMeetProfile(key: string): Promise<void> {
    return this.idempotent('meet_delete_profile', key, '', async () => {
      await this.gate();
      meetV5Mock.hasProfile = false;
    });
  }
}

export class MockMeetSubscriptionRepository extends MockRepo {
  async getMyEntitlements(): Promise<MeetEntitlements> {
    await this.gate();
    const store = this.behavior.meetPlanStore;
    return store ? { renewing: { store } } : {};
  }
}

export class MockMeetSafetyRepository extends MockRepo {
  async blockedProfiles(): Promise<MeetBlockedProfile[]> {
    await this.gate();
    return meetV5Mock.blocked.map((b) => ({ ...b }));
  }

  unblock(profileId: string, key: string): Promise<void> {
    return this.idempotent('meet_unblock', key, profileId, async () => {
      await this.gate();
      meetV5Mock.blocked = meetV5Mock.blocked.filter((b) => b.profileId !== profileId);
    });
  }
}
