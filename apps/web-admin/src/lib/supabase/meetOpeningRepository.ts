// The opening checklist and the testers of Meet (20261126120100_meet_v5_contract.sql), a super
// admin's alone. Both reads are written to the audit log by the function that answers them, and
// both changes need a fresh authenticator code.

import { TESTER_LIMIT } from '@/lib/meetOpening';
import { AppError } from '@/mocks/errors';
import type { MeetChecklistItem, MeetTester } from '@/mocks/types';

import { SupabaseAdminRepo, UUID } from './base';
import { mapChecklistItem, mapTester } from './meetOpeningMappers';

export class SupabaseMeetOpeningRepository extends SupabaseAdminRepo {
  async listChecklist(): Promise<MeetChecklistItem[]> {
    const items = (await this.gw.rpcRows('admin_meet_readiness')).map(mapChecklistItem);
    const names = await this.staffNames(items.map((item) => item.changedBy));
    return items.map((item) => ({ ...item, changedByName: names[item.changedBy ?? ''] }));
  }

  /** Ticking a line opens nothing: it only stops being in the way. */
  async setChecklistItem(
    id: string,
    done: boolean,
    note: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.requireRecentMfa('meetSafety.approve');
    await this.gw.rpc('admin_meet_set_readiness', {
      p_idempotency_key: idempotencyKey,
      p_item: id,
      p_done: done,
      p_note: note,
    });
  }

  async listTesters(): Promise<MeetTester[]> {
    const rows = await this.gw.rpcRows('admin_meet_testers', { p_limit: TESTER_LIMIT });
    const testers = rows.map(mapTester);
    const names = await this.staffNames(testers.map((tester) => tester.addedBy));
    return testers.map((tester) => ({ ...tester, addedByName: names[tester.addedBy ?? ''] }));
  }

  /** The server keeps [note] with the tester, so taking somebody off the list has none. */
  async setTester(
    accountId: string,
    on: boolean,
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    if (!UUID.test(accountId)) throw new AppError('ERR_PROFILE_NOT_FOUND');
    await this.requireRecentMfa('meetSafety.approve');
    await this.gw.rpc(
      'admin_meet_set_tester',
      { p_idempotency_key: idempotencyKey, p_user_id: accountId, p_on: on, p_note: note },
      { keepNull: true },
    );
  }
}
