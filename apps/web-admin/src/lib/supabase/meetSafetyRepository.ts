// The Meet safety page (20261126120300_meet_v5_safety.sql): the reports, one report with its
// evidence and the person it is about, the content that waits, and what staff do about each.
//
// * Every read is written to the audit log by the function that answers it, the queue included.
// * Pictures are named by path and signed with the staff member's own token against `meet-media`,
//   whose read policy admits report evidence and profile photos to Meet moderators and super admins
//   in scope, and evidence never to the person reported. Nothing here keeps a URL.
// * Taking a report asks for no fresh code (admin_meet_take_report), so nothing stands between an
//   alarm and somebody answering it. Every decision does.

import { WAITING_LIMIT } from '@/lib/meetContent';
import { PICTURE_SECONDS, QUEUE_LIMIT } from '@/lib/meetSafety';
import { AppError } from '@/mocks/errors';
import type {
  MeetAgeDecision,
  MeetBanRequest,
  MeetPerson,
  MeetPhotoReason,
  MeetReportDetail,
  MeetReportItem,
  MeetReportOutcome,
  MeetReportStatus,
  MeetSuspensionReason,
  MeetWaitingItem,
} from '@/mocks/types';

import { SupabaseAdminRepo, UUID } from './base';
import {
  mapBanRequest,
  mapPerson,
  mapReportDetail,
  mapReportRow,
  mapWaitingRow,
} from './meetSafetyMappers';

export class SupabaseMeetSafetyRepository extends SupabaseAdminRepo {
  async listReports(status: MeetReportStatus): Promise<MeetReportItem[]> {
    const rows = await this.gw.rpcRows('admin_meet_report_queue', {
      p_status: status,
      p_limit: QUEUE_LIMIT,
    });
    return rows.map(mapReportRow);
  }

  async getReport(reportId: string): Promise<MeetReportDetail> {
    const row = await this.gw.rpc('admin_meet_report_detail', { p_report_id: reportId });
    return mapReportDetail(row as Record<string, unknown>);
  }

  async getPerson(accountId: string): Promise<MeetPerson> {
    if (!UUID.test(accountId)) throw new AppError('ERR_PROFILE_NOT_FOUND');
    const row = await this.gw.rpc('admin_meet_user_summary', { p_user_id: accountId });
    const person = mapPerson(row as Record<string, unknown>);
    return {
      ...person,
      staff: await this.staffNames(
        [...person.suspensions, ...person.refusedPhotos].map((decided) => decided.decidedBy),
      ),
    };
  }


  /** Links in the order asked for; null where the file is not copied yet or was deleted. */
  async openPictures(paths: string[]): Promise<Array<string | null>> {
    const signed = await this.gw.signedUrls('meet-media', paths, PICTURE_SECONDS);
    return paths.map((path) => signed.get(path) ?? null);
  }

  async takeReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.gw.rpc('admin_meet_take_report', {
      p_idempotency_key: idempotencyKey,
      p_report_id: reportId,
    });
  }

  /** Takes the reported content down and leaves the report open. */
  async removeContent(caseId: string, idempotencyKey: string): Promise<void> {
    await this.decideContent(caseId, true, null, idempotencyKey);
  }

  /** In the server's order: somebody who may be under 18, then what was flagged, then the rest. */
  async listWaiting(): Promise<MeetWaitingItem[]> {
    const rows = await this.gw.rpcRows('admin_meet_moderation_queue', { p_limit: WAITING_LIMIT });
    return rows.map(mapWaitingRow);
  }

  async decideContent(
    caseId: string,
    remove: boolean,
    reason: MeetPhotoReason | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.requireRecentMfa('meetSafety.act');
    // p_reason_code has no default. Without one a photo is recorded as removed for "other".
    await this.gw.rpc(
      'admin_meet_decide_case',
      {
        p_idempotency_key: idempotencyKey,
        p_case_id: caseId,
        p_uphold: remove,
        p_reason_code: reason,
      },
      { keepNull: true },
    );
  }

  async resolveReport(
    reportId: string,
    outcome: MeetReportOutcome,
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.requireRecentMfa('meetSafety.act');
    // p_note has no default.
    await this.gw.rpc(
      'admin_meet_resolve_report',
      {
        p_idempotency_key: idempotencyKey,
        p_report_id: reportId,
        p_outcome: outcome,
        p_note: note,
      },
      { keepNull: true },
    );
  }

  /**
   * A report about them stays as it is: closing it is resolveReport. A retry must send the same
   * `until`. Without one it asks for a permanent ban: they are suspended for the longest the role
   * allows, until a second super admin signs it with approveBan.
   */
  async suspend(
    accountId: string,
    until: Date | null,
    reason: MeetSuspensionReason,
    note: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.requireRecentMfa('meetSafety.act');
    await this.gw.rpc(
      'admin_meet_suspend',
      {
        p_idempotency_key: idempotencyKey,
        p_user_id: accountId,
        p_until: until?.toISOString() ?? null,
        p_reason_code: reason,
        p_note: note,
      },
      { keepNull: true },
    );
  }

  async liftSuspension(suspensionId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.requireRecentMfa('meetSafety.act');
    await this.gw.rpc('admin_meet_lift_suspension', {
      p_idempotency_key: idempotencyKey,
      p_suspension_id: suspensionId,
      p_note: note,
    });
  }

  /** The permanent bans that wait for a second super admin, the oldest first. */
  async listBanRequests(): Promise<MeetBanRequest[]> {
    const rows = await this.gw.selectList(
      'approvals',
      'id, payload, requested_by, created_at',
      {
        column: 'subject_kind',
        value: 'meet_ban',
        inColumn: 'status',
        inValues: ['pending'],
        orderBy: 'created_at',
      },
    );
    const requests = rows.map(mapBanRequest);
    const names = await this.staffNames(requests.map((r) => r.requestedBy));
    return requests.map((r) => ({ ...r, requestedByName: names[r.requestedBy] }));
  }

  async approveBan(approvalId: string, idempotencyKey: string): Promise<void> {
    await this.requireRecentMfa('meetSafety.approve');
    await this.gw.rpc('admin_meet_approve_ban', {
      p_idempotency_key: idempotencyKey,
      p_approval_id: approvalId,
    });
  }

  /** [birthDate] as it was typed, "2004-02-29": through a Date it could move by a day. */
  async correctBirthDate(
    accountId: string,
    birthDate: string,
    evidenceNote: string,
    idempotencyKey: string,
  ): Promise<MeetAgeDecision> {
    await this.requireRecentMfa('meetSafety.approve');
    const row = (await this.gw.rpc('admin_meet_correct_birth_date', {
      p_idempotency_key: idempotencyKey,
      p_user_id: accountId,
      p_birth_date: birthDate,
      p_evidence_note: evidenceNote,
    })) as Record<string, unknown>;
    return {
      adult: row['status'] === 'eligible',
      age: typeof row['age'] === 'number' ? row['age'] : undefined,
    };
  }
}
