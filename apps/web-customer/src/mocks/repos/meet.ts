// Suskii Meet on the mock backend. Mirrors MockMeetupRepository in
// packages/suskii_data/lib/src/mock/mock_repositories.dart and the rules of
// supabase/migrations/20261024120100_suskii_meet.sql, 20261222130000_meet_under_18_try_again.sql,
// 20261222130100_meetup_reports.sql and 20261222130200_meetup_called_off.sql.

import { AppError, ErrorCodes } from '../errors';
import type { GeoPoint, Meetup, MeetupAttendee, MeetupDraft, MeetupReport, MeetupTopic } from '../types';
import { MockRepo } from './base';
import { meetEligibility, meetV5Mock } from './meetV5';

interface StoredMeetup {
  meetup: Meetup;
  hostId: string;
  /** People from outside the demo already going. */
  baseCount: number;
  going: Map<string, string>;
  /** Staff took it down: cancelled, and open only to the people going. */
  takenDown?: boolean;
}

const HOUR = 3_600_000;
const REPORTS_PER_DAY = 20;

function km(a: GeoPoint, b: GeoPoint): number {
  const x =
    ((b.longitude - a.longitude) * Math.PI) / 180 * Math.cos((((a.latitude + b.latitude) / 2) * Math.PI) / 180);
  const y = ((b.latitude - a.latitude) * Math.PI) / 180;
  return Math.round(Math.sqrt(x * x + y * y) * 6371 * 10) / 10;
}

export class MockMeetupRepository extends MockRepo {
  private readonly store = new Map<string, StoredMeetup>();
  private readonly reports: { by: string; at: number }[] = [];
  private seeded = false;

  private seed(): void {
    if (this.seeded) return;
    this.seeded = true;
    const day = new Date(this.now());
    day.setHours(10, 0, 0, 0);
    const start = day.getTime() + 2 * 24 * HOUR;
    const add = (
      id: string,
      hostId: string,
      title: string,
      description: string,
      topic: MeetupTopic,
      venueName: string,
      venue: GeoPoint,
      startsAt: number,
      hours: number,
      capacity: number,
      baseCount: number,
    ) =>
      this.store.set(id, {
        hostId,
        baseCount,
        going: new Map(),
        meetup: {
          id,
          title,
          description,
          topic,
          venueName,
          venue,
          startsAt: new Date(startsAt).toISOString(),
          endsAt: new Date(startsAt + hours * HOUR).toISOString(),
          capacity,
          attendeeCount: 0,
          status: 'published',
          hostFirstName: '',
          isHost: false,
          isAttending: false,
        },
      });
    add('meet-1', 'user-chidi', 'Saturday book club',
      'We read one novel a month and talk about it over tea.', 'learning',
      'Terra Kulture, Victoria Island', { latitude: 6.43, longitude: 3.42 }, start, 2, 20, 6);
    add('meet-2', 'user-ada', 'Morning run, Ikoyi bridge',
      'An easy 5 km at conversation pace. All levels welcome.', 'sports_fitness',
      'Falomo roundabout, Ikoyi', { latitude: 6.4446, longitude: 3.4256 }, start + 20 * HOUR, 1, 15, 15);
    add('meet-3', 'user-chidi', 'Tech founders networking',
      'Short intros, then open conversation. Bring a card.', 'business_networking',
      'Co-Creation Hub, Yaba', { latitude: 6.5095, longitude: 3.3711 }, start + 103 * HOUR, 3, 40, 12);
    // Ada was going to this one when staff took it down.
    add('meet-4', 'user-chidi', 'Quick money evening',
      'Bring cash and double it.', 'other',
      'Obalende bus stop', { latitude: 6.4433, longitude: 3.4134 }, start + 5 * HOUR, 2, 30, 0);
    const down = this.store.get('meet-4')!;
    down.takenDown = true;
    down.meetup.status = 'cancelled';
    down.going.set('user-ada', this.now().toISOString());
  }

  /** `private.meet_account_refused`: only what they have a part in is left to them. */
  private get turnedAway(): boolean {
    const eligibility = meetEligibility(this.behavior, this.currentUser.id);
    return eligibility === 'refused' || eligibility === 'unavailable';
  }

  /** `private.meet_end_meetups`: somebody turned away hosts nothing and goes to nothing. */
  private endForTurnedAway(): void {
    const now = this.now().getTime();
    for (const [uid, answer] of meetV5Mock.checkedIn) {
      if (answer !== 'refused') continue;
      for (const s of this.store.values()) {
        if (Date.parse(s.meetup.endsAt) <= now) continue;
        if (s.hostId === uid) s.meetup = { ...s.meetup, status: 'cancelled' };
        s.going.delete(uid);
      }
    }
  }

  /** `private.meetup_visible_to`: never across a block; somebody going sees it whatever became of
   * it; its host also sees one they called off; anybody else only while it is on. */
  private visible(s: StoredMeetup): boolean {
    const uid = this.currentUser.id;
    if (this.isBlockedPair(s.hostId, uid)) return false;
    if (s.going.has(uid)) return true;
    return !s.takenDown && (s.meetup.status === 'published' || s.hostId === uid);
  }

  private view(s: StoredMeetup, near?: GeoPoint): Meetup {
    const uid = this.currentUser.id;
    const host = this.db.users[s.hostId];
    return {
      ...s.meetup,
      description: s.takenDown ? '' : s.meetup.description,
      attendeeCount: s.baseCount + s.going.size,
      hostFirstName: s.takenDown ? '' : ((host?.displayName ?? '').split(' ')[0] ?? ''),
      isHost: s.hostId === uid,
      isAttending: s.going.has(uid),
      distanceKm: near ? km(near, s.meetup.venue) : undefined,
    };
  }

  private find(id: string): StoredMeetup {
    this.seed();
    this.endForTurnedAway();
    const s = this.store.get(id);
    if (!s || !this.visible(s)) throw new AppError(ErrorCodes.meetupNotFound);
    return s;
  }

  /** `private.meet_meetup_refusal_raise`, before the key is used: the same one goes through later. */
  private requireAge(): void {
    if (this.turnedAway) throw new AppError(ErrorCodes.meetUnavailable);
    if (meetEligibility(this.behavior, this.currentUser.id) === 'none' && this.behavior.meetOn) {
      throw new AppError(ErrorCodes.meetEligibilityRequired);
    }
  }

  async listMeetups(options: { near?: GeoPoint; radiusKm?: number; topic?: MeetupTopic } = {}): Promise<Meetup[]> {
    await this.gate();
    this.seed();
    if (this.turnedAway) throw new AppError(ErrorCodes.meetUnavailable);
    this.endForTurnedAway();
    const now = this.now().getTime();
    const radius = options.radiusKm ?? 50;
    return [...this.store.values()]
      .filter(
        (s) =>
          this.visible(s) &&
          s.meetup.status === 'published' &&
          Date.parse(s.meetup.endsAt) > now &&
          (!options.topic || s.meetup.topic === options.topic),
      )
      .map((s) => this.view(s, options.near))
      .filter((m) => m.distanceKm === undefined || m.distanceKm <= radius)
      .sort((a, b) => Date.parse(a.startsAt) - Date.parse(b.startsAt));
  }

  async myMeetups(): Promise<Meetup[]> {
    await this.gate();
    this.seed();
    this.endForTurnedAway();
    return [...this.store.values()]
      .filter((s) => this.visible(s))
      .map((s) => this.view(s))
      .filter((m) => m.isHost || m.isAttending)
      .sort((a, b) => Date.parse(b.startsAt) - Date.parse(a.startsAt));
  }

  async getMeetup(id: string): Promise<Meetup> {
    await this.gate();
    const m = this.view(this.find(id));
    if (this.turnedAway && !m.isHost && !m.isAttending) throw new AppError(ErrorCodes.meetupNotFound);
    return m;
  }

  async createMeetup(draft: MeetupDraft, idempotencyKey: string): Promise<string> {
    await this.gate();
    this.seed();
    this.requireAge();
    return this.idempotent('createMeetup', idempotencyKey, `${draft.title}|${draft.startsAt}`, () => {
      const now = this.now().getTime();
      const title = draft.title.trim();
      const venueName = draft.venueName.trim();
      if (
        title.length < 3 || title.length > 80 || venueName.length < 2 || venueName.length > 120 ||
        draft.description.length > 1000 || draft.capacity < 2 || draft.capacity > 500
      ) {
        throw new AppError(ErrorCodes.invalidState);
      }
      const start = Date.parse(draft.startsAt);
      const end = Date.parse(draft.endsAt);
      if (start < now + 30 * 60_000 || start > now + 90 * 24 * HOUR || end <= start || end > start + 24 * HOUR) {
        throw new AppError(ErrorCodes.meetupTimeInvalid);
      }
      const uid = this.currentUser.id;
      const hosted = [...this.store.values()].filter(
        (s) => s.hostId === uid && s.meetup.status === 'published' && Date.parse(s.meetup.endsAt) > now,
      );
      if (hosted.length >= 3) throw new AppError(ErrorCodes.meetupLimitReached);
      const id = `meet-${now}-${this.store.size + 1}`;
      this.store.set(id, {
        hostId: uid,
        baseCount: 0,
        going: new Map(),
        meetup: {
          id,
          title,
          description: draft.description.trim(),
          topic: draft.topic,
          venueName,
          venue: draft.venue,
          startsAt: new Date(start).toISOString(),
          endsAt: new Date(end).toISOString(),
          capacity: draft.capacity,
          attendeeCount: 0,
          status: 'published',
          hostFirstName: '',
          isHost: true,
          isAttending: false,
        },
      });
      return id;
    });
  }

  async joinMeetup(id: string, idempotencyKey: string): Promise<number> {
    await this.gate();
    this.requireAge();
    return this.idempotent('joinMeetup', idempotencyKey, id, () => {
      const s = this.find(id);
      const m = this.view(s);
      if (m.isHost) throw new AppError(ErrorCodes.invalidState);
      if (m.isAttending) return m.attendeeCount;
      if (m.status !== 'published' || Date.parse(m.startsAt) <= this.now().getTime()) {
        throw new AppError(ErrorCodes.meetupClosed);
      }
      if (m.attendeeCount >= m.capacity) throw new AppError(ErrorCodes.meetupFull);
      s.going.set(this.currentUser.id, this.now().toISOString());
      return m.attendeeCount + 1;
    });
  }

  async leaveMeetup(id: string): Promise<boolean> {
    await this.gate();
    return this.find(id).going.delete(this.currentUser.id);
  }

  async cancelMeetup(id: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    await this.idempotent('cancelMeetup', idempotencyKey, id, () => {
      const s = this.find(id);
      if (s.hostId !== this.currentUser.id) throw new AppError(ErrorCodes.meetupNotFound);
      s.meetup = { ...s.meetup, status: 'cancelled' };
      return true;
    });
  }

  async attendees(id: string): Promise<MeetupAttendee[]> {
    await this.gate();
    const s = this.find(id);
    const m = this.view(s);
    if (!m.isHost && !m.isAttending) throw new AppError(ErrorCodes.meetupNotFound);
    if (this.turnedAway) return [];
    return [
      ...(s.takenDown ? [] : [{ firstName: m.hostFirstName, isHost: true, joinedAt: m.startsAt }]),
      ...[...s.going.entries()].map(([userId, joinedAt]) => ({
        firstName: (this.db.users[userId]?.displayName ?? '').split(' ')[0] ?? '',
        isHost: false,
        joinedAt,
      })),
    ];
  }

  async reportMeetup(id: string, report: MeetupReport, idempotencyKey: string): Promise<boolean> {
    await this.gate();
    const details = report.details?.trim() ?? '';
    return this.idempotent(
      'reportMeetup',
      idempotencyKey,
      `${id}|${report.reason}|${details}|${report.block}`,
      () => {
        const uid = this.currentUser.id;
        const s = this.find(id);
        if (s.hostId === uid || details.length > 2000) throw new AppError(ErrorCodes.invalidArgument);
        const now = this.now().getTime();
        if (this.reports.filter((r) => r.by === uid && r.at > now - 24 * HOUR).length >= REPORTS_PER_DAY) {
          throw new AppError(ErrorCodes.rateLimited);
        }
        this.reports.push({ by: uid, at: now });
        if (report.block) {
          (this.db.blocks[uid] ??= []).push(s.hostId);
          // The host's other meet-ups leave the lists too, and with them the button that gives a
          // place up.
          for (const other of this.store.values()) if (other.hostId === s.hostId) other.going.delete(uid);
        }
        return report.block;
      },
    );
  }
}
