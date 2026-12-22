// The Reports page: errand and meet-up reports, what the filter found, and what staff do about
// them. Refuses what resolve_user_report and decide_moderation_case refuse, with the same codes and
// details, and settles a case and its reports together as they do.

import { REPORTS_LIMIT, REPORT_NOTE_LIMIT, sentByThem } from '../../lib/userReports';
import { AppError } from '../errors';
import type { AdminUser, CaseDetail, FoundItem, UserReport } from '../types';
import {
  createUserReportsData,
  type MockUserCase,
  type MockUserReport,
  type MockUserReportsData,
} from '../userReportsData';
import { MockRepo } from './base';

const HOUR = 3_600_000;
const NOT_AGREED = ['draft', 'published', 'offers_received', 'negotiating'];

const waits = (report: MockUserReport) =>
  report.status === 'open' || report.status === 'reviewing';
const isChildSafety = (report: MockUserReport) =>
  report.reason === 'child_safety' || report.reason === 'underage';

export class MockUserReportsRepository extends MockRepo {
  private readonly data: MockUserReportsData = createUserReportsData(new Date());

  async listReports(): Promise<UserReport[]> {
    await this.gate();
    const admin = this.requirePermission('reports.read');
    this.audit('report.queue.read', 'reports');
    return Object.values(this.data.reports)
      .filter((r) => waits(r) && r.subjectId !== admin.id && this.inScope(admin, r.country))
      .map((r) => this.item(r))
      .sort(
        (a, b) =>
          Number(b.urgent) - Number(a.urgent) ||
          a.dueAt.getTime() - b.dueAt.getTime() ||
          a.createdAt.getTime() - b.createdAt.getTime(),
      )
      .slice(0, REPORTS_LIMIT);
  }

  async takeReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('reports.act');
    await this.idempotent('resolve_user_report', idempotencyKey, `${reportId}:reviewing`, () => {
      const report = this.findReport(admin, reportId);
      if (report.status !== 'open') throw new AppError('ERR_ILLEGAL_TRANSITION');
      for (const r of this.about(report)) if (r.status === 'open') r.status = 'reviewing';
      this.audit('report.resolve', `reports/${reportId}`);
    });
  }

  async closeReport(
    reportId: string,
    outcome: 'actioned' | 'dismissed',
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('reports.act');
    if ((note ?? '').trim().length > REPORT_NOTE_LIMIT) throw new AppError('ERR_INVALID_ARGUMENT');
    const args = `${reportId}:${outcome}:${note ?? ''}`;
    await this.idempotent('resolve_user_report', idempotencyKey, args, () => {
      const report = this.findReport(admin, reportId);
      const about = this.about(report);
      for (const r of about) if (note) r.note = note;
      const found = this.data.cases[report.caseId ?? ''];
      if (found?.status === 'open') this.settle(found, outcome === 'actioned');
      else for (const r of about) if (waits(r)) r.status = outcome;
      this.audit('report.resolve', `reports/${reportId}`);
    });
  }

  async listFound(): Promise<FoundItem[]> {
    await this.gate();
    const admin = this.requirePermission('reports.read');
    return Object.values(this.data.cases)
      .filter((c) => c.status === 'open' && c.authorId !== admin.id)
      .filter((c) => this.inScope(admin, c.country))
      .filter((c) => !this.reportsOn(c.id).some(waits))
      .sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime())
      .slice(0, REPORTS_LIMIT)
      .map((c) => this.found(c));
  }

  async getCase(caseId: string): Promise<CaseDetail> {
    await this.gate();
    const admin = this.requirePermission('reports.read');
    const found = this.findCase(admin, caseId);
    this.audit('moderation.case.read', `moderation_cases/${caseId}`);
    return { ...this.found(found), content: { ...found.content } };
  }

  async decideCase(caseId: string, takeDown: boolean, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('reports.act');
    await this.idempotent('decide_moderation_case', idempotencyKey, `${caseId}:${takeDown}`, () => {
      const found = this.findCase(admin, caseId);
      if (sentByThem(this.reportsOn(caseId), admin.id)) {
        throw new AppError('ERR_PERMISSION_DENIED', { details: 'your own report' });
      }
      if (found.status !== 'open') throw new AppError('ERR_ILLEGAL_TRANSITION');
      this.settle(found, takeDown);
      this.audit('moderation.decide', `moderation_cases/${caseId}`);
    });
  }

  private reportsOn(caseId: string): MockUserReport[] {
    return Object.values(this.data.reports).filter((r) => r.caseId === caseId);
  }

  private about(report: MockUserReport): MockUserReport[] {
    return report.caseId ? this.reportsOn(report.caseId) : [report];
  }

  private findReport(admin: AdminUser, reportId: string): MockUserReport {
    const report = this.data.reports[reportId];
    if (!report || report.subjectId === admin.id || !this.inScope(admin, report.country)) {
      throw new AppError('ERR_REPORT_NOT_FOUND');
    }
    if (sentByThem(this.about(report), admin.id)) {
      throw new AppError('ERR_PERMISSION_DENIED', { details: 'your own report' });
    }
    if (!waits(report)) throw new AppError('ERR_ILLEGAL_TRANSITION');
    return report;
  }

  private findCase(admin: AdminUser, caseId: string): MockUserCase {
    const found = this.data.cases[caseId];
    if (!found || found.authorId === admin.id || !this.inScope(admin, found.country)) {
      throw new AppError('ERR_MODERATION_CASE_NOT_FOUND');
    }
    return found;
  }

  private settle(found: MockUserCase, takeDown: boolean): void {
    found.status = takeDown ? 'upheld' : 'overturned';
    for (const report of this.reportsOn(found.id)) {
      if (waits(report)) report.status = takeDown ? 'actioned' : 'dismissed';
    }
    const { content } = found;
    if (!takeDown) return;
    if (content.kind === 'meetup') content.status = 'cancelled';
    if (content.kind === 'request' && NOT_AGREED.includes(content.status)) {
      content.status = 'cancelled';
    }
  }

  private item(report: MockUserReport): UserReport {
    const { people, cases } = this.data;
    const about = this.about(report).filter(waits);
    const hoursFor = (r: MockUserReport) => (isChildSafety(r) ? 2 : 24);
    const content = cases[report.caseId ?? '']?.content;
    return {
      id: report.id,
      kind: report.kind,
      status: report.status === 'reviewing' ? 'reviewing' : 'open',
      reason: report.reason,
      details: report.details,
      createdAt: report.createdAt,
      urgent: about.some(isChildSafety),
      dueAt: new Date(
        Math.min(...about.map((r) => r.createdAt.getTime() + hoursFor(r) * HOUR)),
      ),
      caseId: report.caseId,
      reporterId: report.reporterId,
      reporterName: people[report.reporterId ?? ''],
      subjectId: report.subjectId,
      subjectName: people[report.subjectId ?? ''],
      errand: report.errand,
      meetup: content?.kind === 'meetup' ? { title: content.title } : undefined,
    };
  }

  private found({ id, kind, authorId, createdAt, source, findings }: MockUserCase): FoundItem {
    return { caseId: id, kind, authorId, createdAt, source, findings };
  }
}
