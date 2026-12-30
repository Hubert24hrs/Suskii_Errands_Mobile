// Suskii Meet v5 account controls on the mock backend. Meet is off, as in the
// app's mock, so /meet is the meet-ups page; `mockBehavior.meetOn` turns it on.

import { ageOn } from '@/lib/meetAge';
import type { MockBehavior } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type {
  MeetBlockedProfile,
  MeetEligibility,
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
  guidelines: { requiredVersion: 1, url: 'https://suskiierrand.com/en/legal/meet-guidelines' },
  /** What `checkIn` answered each account. */
  checkedIn: new Map<string, MeetEligibility>(),
};

export function meetEligibility(behavior: MockBehavior, userId: string): MeetEligibility {
  return meetV5Mock.checkedIn.get(userId) ?? (behavior.meetAgeGiven ? 'eligible' : 'none');
}

export class MockMeetAccessRepository extends MockRepo {
  async getState(): Promise<MeetState> {
    await this.gate();
    if (!this.behavior.meetOn) return { v5: false, suspended: false };
    return {
      v5: true,
      eligibility: meetEligibility(this.behavior, this.currentUser.id),
      guidelines: { ...meetV5Mock.guidelines },
      profile: meetV5Mock.hasProfile && this.behavior.meetAgeGiven
        ? {
            id: 'meet-p-ada',
            status: this.behavior.meetSignUpLeft ? 'draft' : 'active',
            discoverable: meetV5Mock.discoverable,
            paused: meetV5Mock.paused,
            verified: false,
          }
        : undefined,
      suspended: this.behavior.meetRefusal === ErrorCodes.meetSuspended,
    };
  }

  async checkIn(
    birthDate: string,
    guidelinesVersion: number,
    idempotencyKey: string,
  ): Promise<MeetEligibility> {
    await this.gate();
    if (!this.behavior.meetOn) throw new AppError(ErrorCodes.featureUnavailable);
    const age = /^\d{4}-\d{2}-\d{2}$/.test(birthDate) ? ageOn(birthDate, this.now()) : -1;
    if (age < 0 || age > 99) throw new AppError(ErrorCodes.invalidArgument);
    if (guidelinesVersion !== meetV5Mock.guidelines.requiredVersion) {
      throw new AppError(ErrorCodes.meetGuidelinesOutdated);
    }
    return this.idempotent('meet_check_in', idempotencyKey, `${age >= 18}|${guidelinesVersion}`, () => {
      const me = this.currentUser.id;
      const before = meetEligibility(this.behavior, me);
      if (before === 'eligible') throw new AppError(ErrorCodes.meetAgeAlreadySet);
      const answer = before === 'none' ? (age >= 18 ? 'eligible' : 'refused') : before;
      meetV5Mock.checkedIn.set(me, answer);
      return answer;
    });
  }
}

export class MockMeetProfileRepository extends MockRepo {
  async getMyProfile(): Promise<MeetMyProfile> {
    await this.gate();
    if (this.behavior.meetRefusal) throw new AppError(this.behavior.meetRefusal);
    return {
      profile: meetV5Mock.hasProfile
        ? {
            id: 'meet-p-ada',
            status: this.behavior.meetSignUpLeft ? 'pending_review' : 'active',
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
  /** `private.meet_require_safety`: open to somebody suspended or on the old guidelines, closed to
   * an account that cannot use Meet. */
  private requireSafety(): void {
    if (this.behavior.meetRefusal === ErrorCodes.meetUnavailable) {
      throw new AppError(ErrorCodes.meetUnavailable);
    }
  }

  async blockedProfiles(): Promise<MeetBlockedProfile[]> {
    await this.gate();
    if (this.behavior.meetBlocksUnread) throw new AppError(ErrorCodes.network);
    this.requireSafety();
    return meetV5Mock.blocked.map((b) => ({ ...b }));
  }

  unblock(profileId: string, key: string): Promise<void> {
    return this.idempotent('meet_unblock', key, profileId, async () => {
      await this.gate();
      this.requireSafety();
      meetV5Mock.blocked = meetV5Mock.blocked.filter((b) => b.profileId !== profileId);
    });
  }
}
