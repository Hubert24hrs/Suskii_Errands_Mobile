// The Reports page: errand and meet-up reports, what the filter found, and what staff do about
// them. Refuses what resolve_user_report and decide_moderation_case refuse, with the same codes and
// details, and settles a case and its reports together as they do. What goes on to Meet safety does
// not show up there: the two pages have demo data of their own, and that one starts with a report
// that came from here.

import {
  CHILD_WAITS,
  REPORTS_LIMIT,
  REPORT_NOTE_LIMIT,
  SENT_UP,
  isAboutChild,
  sentByThem,
} from '../../lib/userReports';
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
/** It only waits for a super admin, until another report about a child comes in. */
const isSentUp = (reports: MockUserReport[]) =>
  reports.some((r) => r.escalatedAt) && !reports.some((r) => isAboutChild(r) && !r.escalatedAt);

export class MockUserReportsRepository extends MockRepo {
  private readonly data: MockUserReportsData = createUserReportsData(new Date());

  async listReports(): Promise<UserReport[]> {
    await this.gate();
    const admin = this.requirePermission('reports.read');
    this.audit('report.queue.read', 'reports');
    return Object.values(this.data.reports)
      .filter((r) => waits(r) && r.subjectId !== admin.id && this.inScope(admin, r.country))
      .map((r) => ({ ...this.item(r), sentUp: isSentUp(this.live(r)) }))
      .sort(
        (a, b) =>
          Number(a.sentUp) - Number(b.sentUp) ||
          Number(b.urgent) - Number(a.urgent) ||
          a.dueAt.getTime() - b.dueAt.getTime() ||
          a.createdAt.getTime() - b.createdAt.getTime(),
      )
      .slice(0, REPORTS_LIMIT)
      .map(({ sentUp: _, ...item }) => item);
  }

  async takeReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('reports.act');
    await this.idempotent('resolve_user_report', idempotencyKey, `${reportId}:reviewing`, () => {
      const report = this.findReport(admin, reportId);
      if (report.status !== 'open') throw new AppError('ERR_ILLEGAL_TRANSITION');
      for (const r of this.live(report)) {
        if (r === report || (r.status === 'open' && !isAboutChild(r))) this.take(r, admin);
      }
    });
  }

  async closeReport(
    reportId: string,
    outcome: 'actioned' | 'dismissed',
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('reports.act');
    if ((note ?? '').trim().length > REPORT_NOTE_LIMIT) throw new AppError('ERR_INVALID_ARGUMENT');
    const args = `${reportId}:${outcome}:${note ?? ''}`;
    await this.idempotent('resolve_user_report', idempotencyKey, args, () => {
      const report = this.findReport(admin, reportId);
      this.refuseWhileChildWaits(report);
      this.refuseSentUp(admin, this.live(report));
      if (outcome === 'dismissed' && !note && isAboutChild(report)) {
        throw new AppError('ERR_INVALID_ARGUMENT', { details: 'note' });
      }
      for (const r of this.live(report)) {
        r.note = note ?? r.note;
        r.status = outcome;
        this.audit('report.resolve', `reports/${r.id}`);
      }
      const found = this.data.cases[report.caseId ?? ''];
      if (found?.status === 'open') this.settle(found, outcome === 'actioned');
    });
  }

  async escalateReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('reports.act');
    await this.idempotent('resolve_user_report', idempotencyKey, `${reportId}:escalated`, () => {
      const report = this.findReport(admin, reportId);
      if (report.escalatedAt) throw new AppError('ERR_ILLEGAL_TRANSITION');
      this.refuseWhileChildWaits(report);
      for (const r of this.live(report)) {
        if (r.escalatedAt) continue;
        this.take(r, admin);
        r.escalatedAt = this.now();
      }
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
    return {
      ...this.found(found),
      authorCountry: found.authorId && found.country,
      takenDown: found.status === 'upheld',
      content: { ...found.content },
    };
  }

  async decideCase(caseId: string, takeDown: boolean, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('reports.act');
    await this.idempotent('decide_moderation_case', idempotencyKey, `${caseId}:${takeDown}`, () => {
      const found = this.findCase(admin, caseId);
      const live = this.reportsOn(caseId).filter(waits);
      if (sentByThem(this.reportsOn(caseId), admin.id)) {
        throw new AppError('ERR_PERMISSION_DENIED', { details: 'your own report' });
      }
      this.refuseSentUp(admin, live);
      if (found.status !== 'open') throw new AppError('ERR_ILLEGAL_TRANSITION');
      if (live.some(isAboutChild)) {
        throw new AppError('ERR_ILLEGAL_TRANSITION', { details: CHILD_WAITS });
      }
      for (const r of live) r.status = takeDown ? 'actioned' : 'dismissed';
      this.settle(found, takeDown);
    });
  }

  private reportsOn(caseId: string): MockUserReport[] {
    return Object.values(this.data.reports).filter((r) => r.caseId === caseId);
  }

  private about(report: MockUserReport): MockUserReport[] {
    return report.caseId ? this.reportsOn(report.caseId) : [report];
  }

  private live(report: MockUserReport): MockUserReport[] {
    return this.about(report).filter(waits);
  }

  private take(report: MockUserReport, admin: AdminUser): void {
    report.status = 'reviewing';
    report.taken ??= { accountId: admin.id, name: admin.name.split(' ')[0], at: this.now() };
    this.audit('report.resolve', `reports/${report.id}`);
  }

  /** Nothing is decided over the head of a report about a child nobody has read. */
  private refuseWhileChildWaits(report: MockUserReport): void {
    const waiting = this.live(report).some(
      (r) => r !== report && isAboutChild(r) && (r.status === 'open' || !isAboutChild(report)),
    );
    if (waiting) throw new AppError('ERR_ILLEGAL_TRANSITION', { details: CHILD_WAITS });
  }

  private refuseSentUp(admin: AdminUser, live: MockUserReport[]): void {
    if (admin.role !== 'super_admin' && live.some((r) => r.escalatedAt)) {
      throw new AppError('ERR_PERMISSION_DENIED', { details: SENT_UP });
    }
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
    this.audit('moderation.decide', `moderation_cases/${found.id}`);
    const { content } = found;
    if (!takeDown) return;
    if (content.kind === 'meetup') content.status = 'cancelled';
    if (content.kind === 'request' && NOT_AGREED.includes(content.status)) {
      content.status = 'cancelled';
    }
  }

  private item(report: MockUserReport): UserReport {
    const { people, cases } = this.data;
    const live = this.live(report);
    const hoursFor = (r: MockUserReport) => (isAboutChild(r) ? 2 : 24);
    const working = live.filter((r) => !r.escalatedAt);
    const content = cases[report.caseId ?? '']?.content;
    return {
      id: report.id,
      kind: report.kind,
      status: report.status === 'reviewing' ? 'reviewing' : 'open',
      reason: report.reason,
      details: report.details,
      createdAt: report.createdAt,
      urgent: live.some(isAboutChild),
      dueAt: new Date(
        Math.min(
          ...(working.length > 0 ? working : live).map(
            (r) => r.createdAt.getTime() + hoursFor(r) * HOUR,
          ),
        ),
      ),
      taken: report.taken,
      escalatedAt: report.escalatedAt,
      caseId: report.caseId,
      reporterId: report.reporterId,
      reporterName: people[report.reporterId ?? ''],
      reporterCountry: report.reporterId && report.country,
      subjectId: report.subjectId,
      subjectName: people[report.subjectId ?? ''],
      subjectCountry: report.subjectId && report.country,
      hidesSubject: report.subjectId !== undefined && isAboutChild(report),
      errand: report.errand,
      meetup: content?.kind === 'meetup' ? { title: content.title } : undefined,
    };
  }

  private found({ id, kind, authorId, createdAt, source, findings }: MockUserCase): FoundItem {
    return { caseId: id, kind, authorId, createdAt, source, findings };
  }
}
