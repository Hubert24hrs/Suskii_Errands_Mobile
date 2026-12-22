// The Meet safety page: the reports, one report with its evidence and the person it is about, the
// content that waits, the suspensions, and what staff do about each. Refuses what
// admin_meet_take_report, admin_meet_resolve_report, admin_meet_decide_case, admin_meet_suspend and
// the functions that lift, sign and correct refuse, with the same codes and details.

import { WAITING_LIMIT } from '../../lib/meetContent';
import { QUEUE_LIMIT, closeOutcome, isMoney, isOpenReport, isUrgent } from '../../lib/meetSafety';
import { BAN_REASONS, ageFrom, isRunning, mayLift } from '../../lib/meetSuspensions';
import { AppError } from '../errors';
import {
  createMeetSafetyData,
  type MockMeetBan,
  type MockMeetPerson,
  type MockMeetReport,
  type MockMeetSafetyData,
  type MockMeetWaiting,
} from '../meetSafetyData';
import {
  MEET_SUSPENSION_REASONS,
  type AdminUser,
  type MeetAgeDecision,
  type MeetBanRequest,
  type MeetEvidence,
  type MeetPerson,
  type MeetPersonReport,
  type MeetPhotoReason,
  type MeetReportDetail,
  type MeetReportItem,
  type MeetReportOutcome,
  type MeetReportStatus,
  type MeetSuspensionReason,
  type MeetWaitingItem,
} from '../types';
import { MockRepo } from './base';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const URGENT_HOURS = 2;
const PAUSE_HOURS = 72;
const EVIDENCE_DAYS = 90;
const RECENT_LIMIT = 20;

/** A plain placeholder: the demo needs something to show, never something to look at. */
function placeholder(label: string, hue: number): Blob {
  const svg =
    `<svg xmlns="http://www.w3.org/2000/svg" width="300" height="375" viewBox="0 0 300 375">` +
    `<rect width="300" height="375" fill="hsl(${hue},30%,72%)"/>` +
    `<text x="150" y="195" font-family="sans-serif" font-size="22" text-anchor="middle" fill="#222">${label}</text>` +
    `</svg>`;
  return new Blob([svg], { type: 'image/svg+xml' });
}

function profileOf(person: MockMeetPerson | undefined): MeetReportDetail['profileNow'] {
  const now = person?.profileNow;
  return now && { profile: now.profile, picturePaths: now.pictures.map((p) => p.path) };
}

export class MockMeetSafetyRepository extends MockRepo {
  private readonly data: MockMeetSafetyData = createMeetSafetyData(new Date());

  async listReports(status: MeetReportStatus): Promise<MeetReportItem[]> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    this.audit('meet.report_queue.read', `meet_reports/${status}`);
    return Object.values(this.data.reports)
      .filter((r) => r.status === status && r.subjectId !== admin.id)
      .filter((r) => this.inScope(admin, r.country))
      .slice(0, QUEUE_LIMIT)
      .map((r) => this.item(r));
  }

  async getReport(reportId: string): Promise<MeetReportDetail> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    const report = this.find(admin, reportId);
    this.audit('meet.report.read', `meet_reports/${reportId}`);
    const person = this.personOf(report);
    return {
      ...this.item(report),
      held: person?.holdReason !== undefined,
      reporterId: report.reporterId,
      subjectId: report.subjectId,
      reporterCountry: report.reporterId && report.country,
      subjectCountry: person?.country,
      details: report.details,
      note: report.note,
      resolvedBy: report.resolvedBy,
      evidence: report.evidence,
      picturePaths: report.pictures.map((p) => p.path),
      capturedAt:
        report.evidence.kind === 'none' || report.evidence.kind === 'erased'
          ? undefined
          : report.createdAt,
      keptUntil: report.resolvedAt
        ? new Date(report.resolvedAt.getTime() + EVIDENCE_DAYS * DAY)
        : undefined,
      suspendedUntil: person ? this.suspendedUntil(person) : undefined,
      profileNow: isUrgent(report.reason) ? profileOf(person) : undefined,
    };
  }

  async getPerson(accountId: string): Promise<MeetPerson> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    const person = this.data.people[accountId];
    if (!person || !this.inScope(admin, person.country)) {
      throw new AppError('ERR_PROFILE_NOT_FOUND');
    }
    this.audit('meet.user_summary.read', `users/${accountId}`);
    const about = this.reportsAbout(person);
    const reports = new Map<string, number>();
    for (const r of about) reports.set(r.reason, (reports.get(r.reason) ?? 0) + 1);
    return {
      accountId,
      country: person.country,
      eligibility: person.refusedAsUnder18
        ? { status: 'refused_minor', method: person.ageMethod }
        : { status: 'eligible', method: person.ageMethod, age: person.age },
      profile:
        Object.keys(person.photos).length === 0
          ? undefined
          : {
              status: person.profileStatus,
              discoverable: true,
              paused: false,
              holdReason: person.holdReason,
              verified: person.verified,
              createdAt: person.joinedAt,
            },
      photos: Object.entries(person.photos).map(([status, count]) => ({ status, count })),
      reports: [...reports]
        .map(([reason, count]) => ({ reason, count }))
        .sort((a, b) => b.count - a.count),
      recentReports: about
        .slice(0, RECENT_LIMIT)
        .map(({ id, reason, status, outcome, createdAt }) => ({
          id,
          reason,
          status,
          outcome,
          createdAt,
        })),
      events: Object.entries(person.events).map(([kind, count]) => ({ kind, count })),
      restrictions: [...person.restrictions].sort(
        (a, b) => b.startsAt.getTime() - a.startsAt.getTime(),
      ),
      suspensions: [...person.suspensions]
        .sort((a, b) => b.startsAt.getTime() - a.startsAt.getTime())
        .map((s) => ({
          ...s,
          banRequested: s.approvalId !== undefined && s.endsAt !== undefined,
        })),
      refusedPhotos: person.refusedPhotos.map(({ pictures, ...photo }) => ({
        ...photo,
        picturePaths: pictures.map((p) => p.path),
      })),
      staff: Object.fromEntries(
        [...person.suspensions, ...person.refusedPhotos].flatMap(({ decidedBy }) => {
          const name = decidedBy && this.db.adminUsers[decidedBy]?.name;
          return name ? [[decidedBy, name]] : [];
        }),
      ),
    };
  }

  async openPictures(paths: string[]): Promise<Array<Blob | null>> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    const { reports, waiting, people } = this.data;
    const ready = new Set(
      [
        ...[...Object.values(reports), ...Object.values(waiting)].filter((r) =>
          this.inScope(admin, r.country),
        ),
        ...Object.values(people)
          .filter((p) => this.inScope(admin, p.country))
          .flatMap((p) => [...(p.profileNow ? [p.profileNow] : []), ...p.refusedPhotos]),
      ].flatMap(({ pictures }) => pictures.filter((p) => p.ready).map((p) => p.path)),
    );
    return paths.map((path, i) =>
      ready.has(path) ? placeholder(`Picture ${i + 1}`, 30 + i * 60) : null,
    );
  }

  async takeReport(reportId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    await this.idempotent('admin_meet_take_report', idempotencyKey, reportId, () => {
      const report = this.find(admin, reportId);
      this.refuseOwn(admin, report);
      if (report.status !== 'open') throw new AppError('ERR_ILLEGAL_TRANSITION');
      report.status = 'reviewing';
      report.taken = { accountId: admin.id, name: admin.name.split(' ')[0], at: this.now() };
      this.audit('meet.report.take', `meet_reports/${reportId}`);
    });
  }

  async removeContent(caseId: string, idempotencyKey: string): Promise<void> {
    await this.decideContent(caseId, true, null, idempotencyKey);
  }

  /** Reported content is in this list as well: a report opens the case the list is made of. */
  async listWaiting(): Promise<MeetWaitingItem[]> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    this.audit('meet.moderation_queue.read', 'moderation_cases');
    const { reports, waiting } = this.data;
    return [
      ...Object.values(waiting)
        .filter((w) => w.open && w.accountId !== admin.id && this.inScope(admin, w.country))
        .map((w) => this.waitingItem(w)),
      ...Object.values(reports)
        .filter((r) => r.caseOpen && r.subjectId !== admin.id && this.inScope(admin, r.country))
        .map((r) => this.reportedItem(r)),
    ]
      .sort((a, b) => a.priority - b.priority || a.dueAt.getTime() - b.dueAt.getTime())
      .slice(0, WAITING_LIMIT);
  }

  async decideContent(
    caseId: string,
    remove: boolean,
    reason: MeetPhotoReason | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.act');
    await this.idempotent(
      'admin_meet_decide_case',
      idempotencyKey,
      `${caseId}:${remove}:${reason ?? ''}`,
      () => {
        const report = Object.values(this.data.reports).find((r) => r.caseId === caseId);
        const held = this.data.waiting[caseId];
        const found = report ?? held;
        if (!found || !this.inScope(admin, found.country)) {
          throw new AppError('ERR_MODERATION_CASE_NOT_FOUND');
        }
        if (!(report ? report.caseOpen : held.open)) throw new AppError('ERR_ILLEGAL_TRANSITION');
        if (report) {
          this.refuseOwn(admin, report);
          report.caseOpen = false;
        } else {
          if (held.accountId === admin.id) {
            throw new AppError('ERR_PERMISSION_DENIED', { details: 'your own content' });
          }
          held.open = false;
          this.applyDecision(held, remove, reason);
        }
        this.audit('meet.case.decide', `moderation_cases/${caseId}`, reason ?? undefined);
      },
    );
  }

  private applyDecision(held: MockMeetWaiting, remove: boolean, reason: MeetPhotoReason | null) {
    const person = this.data.people[held.accountId ?? ''];
    if (held.kind === 'meet_photo' && person) {
      const to = remove ? 'rejected' : 'approved';
      person.photos[to] = (person.photos[to] ?? 0) + 1;
      person.photos.pending_review = Math.max(0, (person.photos.pending_review ?? 0) - 1);
    }
    if (!remove || reason !== 'underage_appearance') return;
    // Somebody who may be under 18 is hidden at once, and their report starts the two hours.
    if (person) person.holdReason = 'underage_report';
    const now = this.now();
    const id = `mrep-${held.caseId}`;
    this.data.reports[id] = {
      id,
      origin: 'system',
      reason: 'underage',
      subjectKind: held.kind === 'meet_status' ? 'meet_status' : 'meet_photo',
      subjectId: held.accountId,
      status: 'open',
      createdAt: now,
      dueAt: new Date(now.getTime() + URGENT_HOURS * HOUR),
      held: true,
      country: held.country,
      evidence: { ...held.content, refusedAsUnder18: true } as MeetEvidence,
      pictures: held.pictures,
    };
  }

  async resolveReport(
    reportId: string,
    outcome: MeetReportOutcome,
    note: string | null,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.act');
    if ((note ?? '').trim().length > 1000) throw new AppError('ERR_INVALID_ARGUMENT');
    await this.idempotent(
      'admin_meet_resolve_report',
      idempotencyKey,
      `${reportId}:${outcome}:${note ?? ''}`,
      () => this.resolve(admin, reportId, outcome, note),
    );
    const report = this.data.reports[reportId];
    if (report?.closeFailsOnce === 'unheard') {
      report.closeFailsOnce = undefined;
      throw new AppError('ERR_NETWORK');
    }
  }

  private resolve(
    admin: AdminUser,
    reportId: string,
    outcome: MeetReportOutcome,
    note: string | null,
  ): void {
    const superAdmin = admin.role === 'super_admin';
    const report = this.find(admin, reportId);
    const person = this.personOf(report);
    if (!isOpenReport(report.status)) throw new AppError('ERR_ILLEGAL_TRANSITION');
    this.refuseOwn(admin, report);
    if (report.status === 'escalated' && !superAdmin) {
      throw new AppError('ERR_PERMISSION_DENIED', { details: 'escalated' });
    }
    if (
      (outcome === 'content_removed' && report.caseId === undefined) ||
      ((outcome === 'warned' || outcome === 'restricted' || outcome === 'suspended') && !person)
    ) {
      throw new AppError('ERR_INVALID_ARGUMENT', { details: 'outcome' });
    }
    const money = isMoney(report.reason);
    if (
      money &&
      (outcome === 'content_removed' || outcome === 'warned' || outcome === 'restricted')
    ) {
      throw new AppError('ERR_INVALID_ARGUMENT', {
        details: 'asking for money: suspend for at least 30 days, dismiss or escalate',
      });
    }
    if (outcome === 'suspended') {
      const suspendedUntil = this.suspendedUntil(person!);
      if (closeOutcome({ ...report, suspendedUntil }, this.now()) !== 'suspended') {
        throw new AppError('ERR_INVALID_ARGUMENT', {
          details: 'suspend first (admin_meet_suspend)',
        });
      }
      const again = this.reportsAbout(person!).some(
        (r) => r.id !== reportId && isMoney(r.reason) && r.outcome === 'suspended',
      );
      if (money && !superAdmin && again) {
        throw new AppError('ERR_PERMISSION_DENIED', {
          details: 'a repeat goes to a super admin: escalate it',
        });
      }
    }
    if (report.closeFailsOnce === 'refused' && outcome !== 'escalated') {
      report.closeFailsOnce = undefined;
      throw new AppError('ERR_NETWORK');
    }

    const now = this.now();
    this.audit('meet.report.resolve', `meet_reports/${reportId}`, outcome);
    report.outcome = outcome;
    report.note = note ?? undefined;
    if (outcome === 'escalated') {
      report.status = 'escalated';
      return;
    }
    report.status = outcome === 'dismissed' ? 'dismissed' : 'actioned';
    report.resolvedAt = now;
    report.resolvedBy = admin.id;
    if (outcome === 'content_removed' || outcome === 'dismissed') report.caseOpen = false;
    if (outcome === 'restricted' && person) {
      for (const scope of ['messages', 'new_conversations'] as const) {
        person.restrictions.push({
          scope,
          source: 'moderator',
          reason: report.reason,
          startsAt: now,
          endsAt: new Date(now.getTime() + PAUSE_HOURS * HOUR),
        });
      }
    }
    const stillHeld = Object.values(this.data.reports).some(
      (r) => r.held && r.subjectId === report.subjectId && isOpenReport(r.status),
    );
    if (report.held && person && !stillHeld) person.holdReason = undefined;
  }

  async suspend(
    accountId: string,
    until: Date | null,
    reason: MeetSuspensionReason,
    note: string,
    idempotencyKey: string,
  ): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.act');
    const now = this.now();
    const longest = new Date(now.getTime() + (admin.role === 'super_admin' ? 365 : 30) * DAY);
    if (
      !MEET_SUSPENSION_REASONS.includes(reason) ||
      note.trim().length > 500 ||
      (until === null ? !BAN_REASONS.includes(reason) : until <= now || until > longest)
    ) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    if (accountId === admin.id) throw new AppError('ERR_PERMISSION_DENIED');
    const person = this.data.people[accountId];
    if (!person || !this.inScope(admin, person.country)) {
      throw new AppError('ERR_PROFILE_NOT_FOUND');
    }
    await this.idempotent(
      'admin_meet_suspend',
      idempotencyKey,
      `${accountId}:${until?.toISOString() ?? ''}:${reason}:${note}`,
      () => {
        const id = `msus-${accountId}-${person.suspensions.length + 1}`;
        const approvalId = until === null ? `mban-${id}` : undefined;
        person.suspensions.push({
          id,
          reason,
          startsAt: now,
          endsAt: until ?? longest,
          approvalId,
          decidedBy: admin.id,
          note,
        });
        if (approvalId) {
          this.data.bans[approvalId] = {
            approvalId,
            suspensionId: id,
            accountId,
            reason,
            requestedBy: admin.id,
            requestedAt: now,
            status: 'pending',
          };
        }
        this.audit('meet.suspend', `meet_suspensions/${id}`, reason);
      },
    );
  }

  async liftSuspension(suspensionId: string, note: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.act');
    if (note.trim().length > 500) throw new AppError('ERR_INVALID_ARGUMENT');
    await this.idempotent(
      'admin_meet_lift_suspension',
      idempotencyKey,
      `${suspensionId}:${note}`,
      () => {
        const now = this.now();
        const viewer = { accountId: admin.id, superAdmin: admin.role === 'super_admin' };
        const suspension = Object.values(this.data.people)
          .filter((p) => p.accountId !== admin.id && this.inScope(admin, p.country))
          .flatMap((p) => p.suspensions)
          .find((s) => s.id === suspensionId);
        if (!suspension || !mayLift(suspension, viewer, now)) {
          throw new AppError('ERR_MEET_SUSPENSION_NOT_FOUND');
        }
        suspension.liftedAt = now;
        const ban = this.data.bans[suspension.approvalId ?? ''];
        if (ban?.status === 'pending') ban.status = 'cancelled';
        this.audit('meet.suspension.lift', `meet_suspensions/${suspensionId}`);
      },
    );
  }

  async listBanRequests(): Promise<MeetBanRequest[]> {
    await this.gate();
    const admin = this.requirePermission('meetSafety.read');
    return Object.values(this.data.bans)
      .filter((ban) => ban.status === 'pending' && this.mayRead(admin, ban))
      .sort((a, b) => a.requestedAt.getTime() - b.requestedAt.getTime())
      .map(({ approvalId, accountId, reason, requestedBy, requestedAt }) => ({
        approvalId,
        accountId,
        reason,
        requestedBy,
        requestedByName: this.db.adminUsers[requestedBy]?.name,
        requestedAt,
      }));
  }

  async approveBan(approvalId: string, idempotencyKey: string): Promise<void> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.approve');
    await this.idempotent('admin_meet_approve_ban', idempotencyKey, approvalId, () => {
      const ban = this.data.bans[approvalId];
      const suspension = this.data.people[ban?.accountId]?.suspensions.find(
        (s) => s.id === ban.suspensionId,
      );
      if (!suspension || suspension.liftedAt !== undefined) {
        throw new AppError('ERR_MEET_SUSPENSION_NOT_FOUND');
      }
      if (ban.status !== 'pending') throw new AppError('ERR_ILLEGAL_TRANSITION');
      if (ban.requestedBy === admin.id || ban.accountId === admin.id) {
        throw new AppError('ERR_PERMISSION_DENIED', {
          details: 'a second person signs a permanent ban',
        });
      }
      ban.status = 'approved';
      suspension.endsAt = undefined;
      this.audit('meet.ban.approve', `meet_suspensions/${suspension.id}`);
    });
  }

  async correctBirthDate(
    accountId: string,
    birthDate: string,
    evidenceNote: string,
    idempotencyKey: string,
  ): Promise<MeetAgeDecision> {
    await this.gate();
    const admin = this.requireSensitive('meetSafety.approve');
    const note = evidenceNote.trim();
    const age = ageFrom(birthDate, this.now());
    if (age === undefined || note === '' || note.length > 500) {
      throw new AppError('ERR_INVALID_ARGUMENT');
    }
    if (accountId === admin.id) throw new AppError('ERR_PERMISSION_DENIED');
    const adult = age >= 18;
    return this.idempotent(
      'admin_meet_correct_birth_date',
      idempotencyKey,
      `${accountId}:${adult}:${note}`,
      () => {
        const person = this.data.people[accountId];
        if (!person) {
          throw new AppError('ERR_INVALID_ARGUMENT', { details: 'nothing to correct' });
        }
        person.refusedAsUnder18 = !adult;
        person.ageMethod = 'support_corrected';
        if (adult) person.age = age;
        this.audit('meet.birth_date.correct', `meet_eligibility/${accountId}`);
        return { adult, age: adult ? age : undefined };
      },
    );
  }

  private item(report: MockMeetReport): MeetReportItem {
    const { id, origin, reason, subjectKind, status, outcome, dueAt, createdAt } = report;
    const { resolvedAt, caseId, held, taken } = report;
    return {
      id,
      origin,
      reason,
      subjectKind,
      status,
      outcome,
      dueAt,
      createdAt,
      resolvedAt,
      caseId,
      held,
      taken,
    };
  }

  private waitingItem(held: MockMeetWaiting): MeetWaitingItem {
    const { caseId, kind, priority, dueAt, labels, photoCheck, firstPhoto } = held;
    const { sameFileAccounts, accountId, visibility, content } = held;
    const person = this.data.people[accountId ?? ''];
    return {
      caseId,
      kind,
      priority,
      dueAt,
      labels,
      photoCheck,
      firstPhoto,
      openReports: 0,
      sameFileAccounts,
      accountId,
      country: accountId && held.country,
      visibility,
      content,
      picturePaths: held.pictures.map((p) => p.path),
      held: person?.holdReason !== undefined,
      profileNow: priority === 1 ? profileOf(person) : undefined,
    };
  }

  private reportedItem(report: MockMeetReport): MeetWaitingItem {
    return {
      caseId: report.caseId!,
      kind: report.subjectKind,
      priority: isUrgent(report.reason) ? 1 : 2,
      dueAt: report.dueAt,
      labels: ['report', report.reason],
      firstPhoto: false,
      openReports: isOpenReport(report.status) ? 1 : 0,
      sameFileAccounts: 0,
      accountId: report.subjectId,
      country: this.personOf(report)?.country,
      visibility: 'shown',
      content: report.evidence,
      picturePaths: report.pictures.map((p) => p.path),
      held: this.personOf(report)?.holdReason !== undefined,
    };
  }

  private find(admin: AdminUser, reportId: string): MockMeetReport {
    const report = this.data.reports[reportId];
    if (!report || report.subjectId === admin.id || !this.inScope(admin, report.country)) {
      throw new AppError('ERR_MEET_REPORT_NOT_FOUND');
    }
    return report;
  }

  private personOf(report: MockMeetReport): MockMeetPerson | undefined {
    return report.subjectId === undefined ? undefined : this.data.people[report.subjectId];
  }

  /** Newest first, with the closed ones that are not in the demo's own list. */
  private reportsAbout(person: MockMeetPerson): MeetPersonReport[] {
    return [
      ...Object.values(this.data.reports).filter((r) => r.subjectId === person.accountId),
      ...person.olderReports,
    ].sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());
  }

  /** Whoever asked for it, and otherwise anybody in scope but the person it is about. */
  private mayRead(admin: AdminUser, ban: MockMeetBan): boolean {
    if (ban.requestedBy === admin.id) return true;
    return (
      ban.accountId !== admin.id && this.inScope(admin, this.data.people[ban.accountId].country)
    );
  }

  private refuseOwn(admin: AdminUser, report: MockMeetReport): void {
    if (report.reporterId === admin.id || report.subjectId === admin.id) {
      throw new AppError('ERR_PERMISSION_DENIED', { details: 'your own report' });
    }
  }

  /** The latest end among the suspensions running now (private.meet_suspended_until). */
  private suspendedUntil(person: MockMeetPerson): Date | 'permanent' | undefined {
    const now = this.now();
    const running = person.suspensions.filter((s) => isRunning(s, now));
    if (running.length === 0) return undefined;
    if (running.some((s) => s.endsAt === undefined)) return 'permanent';
    return new Date(Math.max(...running.map((s) => s.endsAt!.getTime())));
  }
}
