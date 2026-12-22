// Reports about errands, people and meet-ups, and what the filter found in what people wrote
// (20261222130100_meetup_reports.sql). The functions check the role and the country, and write to
// the audit log who read the list or a case and who decided it. None asks for a fresh code.

import { REPORTS_LIMIT } from '@/lib/userReports';
import type { CaseDetail, FoundItem, UserReport } from '@/mocks/types';

import { SupabaseAdminRepo } from './base';
import { mapCaseDetail, mapFoundItem, mapUserReport } from './userReportsMappers';

export class SupabaseUserReportsRepository extends SupabaseAdminRepo {
  async listReports(): Promise<UserReport[]> {
    return (await this.gw.rpcRows('user_report_queue', { p_limit: REPORTS_LIMIT })).map(
      mapUserReport,
    );
  }

  /** Takes every report about the same thing that nobody has taken yet. */
  async takeReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.resolve(reportId, 'reviewing', null, idempotencyKey);
  }

  /** Closes every report about the same thing. `actioned` takes it down if there is a case. */
  async closeReport(
    reportId: string,
    outcome: 'actioned' | 'dismissed',
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.resolve(reportId, outcome, note, idempotencyKey);
  }

  private async resolve(
    reportId: string,
    outcome: string,
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gw.rpc('resolve_user_report', {
      p_idempotency_key: idempotencyKey,
      p_report_id: reportId,
      p_outcome: outcome,
      p_note: note,
    });
  }

  async listFound(): Promise<FoundItem[]> {
    return (await this.gw.rpcRows('moderation_queue', { p_limit: REPORTS_LIMIT })).map(
      mapFoundItem,
    );
  }

  async getCase(caseId: string): Promise<CaseDetail> {
    const row = await this.gw.rpc('moderation_case_detail', { p_case_id: caseId });
    return mapCaseDetail(row as Record<string, unknown>);
  }

  async decideCase(caseId: string, takeDown: boolean, idempotencyKey: string): Promise<void> {
    await this.gw.rpc('decide_moderation_case', {
      p_idempotency_key: idempotencyKey,
      p_case_id: caseId,
      p_uphold: takeDown,
    });
  }
}
