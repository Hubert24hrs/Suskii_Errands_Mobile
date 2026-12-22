// The opening checklist and the testers of Meet. Refuses what admin_meet_set_readiness and
// admin_meet_set_tester refuse, with the same codes and details.

import {
  CHECKLIST_NOTE_LIMIT,
  TESTER_LIMIT,
  TESTER_NOTE_LIMIT,
} from '../../lib/meetOpening';
import { AppError } from '../errors';
import { createMeetOpeningData, type MockMeetOpeningData } from '../meetOpeningData';
import type { MeetChecklistItem, MeetTester } from '../types';
import { MockRepo } from './base';

export class MockMeetOpeningRepository extends MockRepo {
  private readonly data: MockMeetOpeningData = createMeetOpeningData(new Date());

  async listChecklist(): Promise<MeetChecklistItem[]> {
    await this.gate();
    this.requirePermission('meetSafety.approve');
    this.audit('meet.readiness.read', 'meet_readiness');
    return Object.values(this.data.checklist).map(({ ticked, published, ...item }) => ({
      ...item,
      done: ticked && published !== false,
      changedByName: this.nameOf(item.changedBy),
    }));
  }

  async setChecklistItem(
    id: string,
    done: boolean,
    note: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.approve');
    if (note.trim().length > CHECKLIST_NOTE_LIMIT) throw new AppError('ERR_INVALID_ARGUMENT');
    await this.idempotent('admin_meet_set_readiness', idempotencyKey, `${id}:${done}:${note}`, () => {
      const item = this.data.checklist[id];
      if (!item || item.auto) {
        throw new AppError('ERR_INVALID_ARGUMENT', {
          details: item ? 'this item is set automatically' : 'not a readiness item',
        });
      }
      Object.assign(item, { ticked: done, note, changedBy: admin.id, changedAt: this.now() });
      this.audit('meet.readiness.set', `meet_readiness/${id}`);
    });
  }

  async listTesters(): Promise<MeetTester[]> {
    await this.gate();
    this.requirePermission('meetSafety.approve');
    this.audit('meet.testers.read', 'meet_testers');
    return Object.values(this.data.testers)
      .sort((a, b) => a.addedAt.getTime() - b.addedAt.getTime())
      .slice(0, TESTER_LIMIT)
      .map((tester) => ({ ...tester, addedByName: this.nameOf(tester.addedBy) }));
  }

  async setTester(
    accountId: string,
    on: boolean,
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.approve');
    if ((note ?? '').trim().length > TESTER_NOTE_LIMIT) throw new AppError('ERR_INVALID_ARGUMENT');
    const { testers } = this.data;
    const known = this.db.users[accountId] ?? this.db.providers[accountId];
    if (!known && !testers[accountId]) throw new AppError('ERR_PROFILE_NOT_FOUND');
    await this.idempotent(
      'admin_meet_set_tester',
      idempotencyKey,
      `${accountId}:${on}:${note ?? ''}`,
      () => {
        if (!on) {
          delete testers[accountId];
        } else {
          // Adding somebody who is on the list already only changes the note.
          const listed: MeetTester = testers[accountId] ?? {
            accountId,
            name: known?.name,
            country: known?.country,
            addedBy: admin.id,
            addedAt: this.now(),
          };
          testers[accountId] = { ...listed, note: note ?? undefined };
        }
        this.audit(on ? 'meet.tester.added' : 'meet.tester.removed', `meet_testers/${accountId}`);
      },
    );
  }

  private nameOf(adminId: string | undefined): string | undefined {
    return adminId === undefined ? undefined : this.db.adminUsers[adminId]?.name;
  }
}
