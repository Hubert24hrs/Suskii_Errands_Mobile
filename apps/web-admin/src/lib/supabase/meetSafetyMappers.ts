// Row → view mapping for the Meet safety page: reports, the person, and what waits for a decision
// (admin_meet_report_queue, admin_meet_report_detail, admin_meet_user_summary and
// admin_meet_moderation_queue build their fields as jsonb). Pure and import-free at runtime, so
// `node --test` loads it. A value the console does not know is kept or dropped, never thrown on: a
// report about a child must open even when one field of it is new.

import type {
  MeetBanRequest,
  MeetEvidence,
  MeetEvidenceMessage,
  MeetPerson,
  MeetReportDetail,
  MeetReportItem,
  MeetReportStatus,
  MeetWaitingItem,
  TakenBy,
} from '@/mocks/types';

type Row = Record<string, unknown>;

function record(value: unknown): Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as Row) : {};
}

function rows(value: unknown): Row[] {
  return Array.isArray(value) ? value.map(record) : [];
}

function text(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value : undefined;
}

function date(value: unknown): Date | undefined {
  if (typeof value !== 'string') return undefined;
  const at = new Date(value);
  return Number.isNaN(at.getTime()) ? undefined : at;
}

function count(value: unknown): number {
  const n = Number(value ?? 0);
  return Number.isFinite(n) ? n : 0;
}

function strings(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((p): p is string => typeof p === 'string' && p !== '')
    : [];
}

/** `{reason: n}` as a list, the largest first. */
function counts(value: unknown): Array<[string, number]> {
  return Object.entries(record(value))
    .map(([key, n]): [string, number] => [key, count(n)])
    .filter(([, n]) => n > 0)
    .sort((a, b) => b[1] - a[1]);
}

/** A status the console does not know reads as open: work to look at, never work that is done. */
function statusFromWire(value: unknown): MeetReportStatus {
  return value === 'reviewing' || value === 'escalated' || value === 'actioned' || value === 'dismissed'
    ? value
    : 'open';
}

function mapTaken(row: Row): TakenBy | undefined {
  const accountId = text(row['taken_by']);
  const at = date(row['taken_at']);
  return accountId && at ? { accountId, name: text(row['taken_by_first_name']), at } : undefined;
}

export function mapReportRow(row: Row): MeetReportItem {
  return {
    id: String(row['report_id']),
    origin: row['origin'] === 'system' ? 'system' : 'member',
    reason: text(row['reason_code']) ?? 'other',
    subjectKind: text(row['subject_kind']) ?? 'none',
    status: statusFromWire(row['status']),
    outcome: text(row['outcome']),
    dueAt: date(row['sla_due_at']) ?? new Date(0),
    createdAt: date(row['created_at']) ?? new Date(0),
    resolvedAt: date(row['resolved_at']),
    caseId: text(row['case_id']),
    held: row['held'] === true,
    taken: mapTaken(row),
  };
}

function mapMessage(row: Row, kindKey: string, atKey: string): MeetEvidenceMessage {
  const kind = text(row[kindKey]) ?? 'text';
  return {
    // `system` lines have no sender, and the snapshot files them under the other person.
    from: kind === 'system' ? 'suskii' : row['from'] === 'other' ? 'other' : 'subject',
    kind,
    body: text(row['body']),
    at: date(row[atKey]),
  };
}

/**
 * The snapshot as `meet_report_subject`, the two under-18 decisions and `meetup_report_to_meet`
 * build it.
 */
export function mapEvidence(value: unknown, subjectKind: string): MeetEvidence {
  if (value === null || value === undefined) {
    return subjectKind === 'none' ? { kind: 'none' } : { kind: 'erased' };
  }
  const snapshot = record(value);
  switch (snapshot['kind']) {
    case 'profile':
      return {
        kind: 'profile',
        firstName: text(snapshot['first_name']),
        bio: text(snapshot['bio']),
        intent: text(snapshot['intent']),
        prompts: rows(snapshot['prompts']).flatMap((p) => {
          const answer = text(p['answer']);
          return answer === undefined ? [] : [{ key: String(p['prompt_key'] ?? ''), answer }];
        }),
        photoCount: rows(snapshot['photos']).length,
      };
    case 'photo': {
      const position = snapshot['position'];
      return {
        kind: 'photo',
        position: typeof position === 'number' ? position : undefined,
        refusedAsUnder18: snapshot['decision'] === 'underage_appearance',
      };
    }
    case 'prompt':
      return {
        kind: 'prompt',
        key: String(snapshot['prompt_key'] ?? ''),
        answer: text(snapshot['answer']),
      };
    case 'message':
      return {
        kind: 'message',
        message: mapMessage(snapshot, 'message_kind', 'sent_at'),
        before: rows(snapshot['context'])
          .map((m) => mapMessage(m, 'kind', 'at'))
          .sort((a, b) => (a.at?.getTime() ?? 0) - (b.at?.getTime() ?? 0)),
      };
    case 'status':
      return {
        kind: 'status',
        photo: snapshot['status_kind'] === 'photo',
        body: text(snapshot['body']),
        audience: text(snapshot['audience']),
        postedAt: date(snapshot['posted_at']),
        refusedAsUnder18: snapshot['decision'] === 'underage_appearance',
      };
    case 'game_answer':
      return {
        kind: 'game_answer',
        gameKey: String(snapshot['game_key'] ?? ''),
        question: text(snapshot['prompt']),
        answer: text(snapshot['text']),
        answeredAt: date(snapshot['answered_at']),
      };
    case 'verification':
      return { kind: 'verification', firstName: text(snapshot['first_name']) };
    case 'meetup':
      return {
        kind: 'meetup',
        title: text(snapshot['title']),
        text: text(snapshot['description']),
        venue: text(snapshot['venue_name']),
        startsAt: date(snapshot['starts_at']),
        endsAt: date(snapshot['ends_at']),
        going: count(snapshot['going']),
        firstName: text(snapshot['first_name']),
      };
    case 'none':
      return { kind: 'none' };
    default:
      return { kind: 'unknown' };
  }
}

/** The whole profile as it is now, sent along when a child may be concerned. */
function mapProfileNow(value: unknown): MeetReportDetail['profileNow'] {
  const profile = record(value);
  if (!profile['snapshot']) return undefined;
  return {
    profile: mapEvidence(profile['snapshot'], 'meet_profile'),
    picturePaths: strings(profile['media']),
  };
}

/** The holds that end with a decision (private.meet_release_hold). */
const isHeld = (reason: unknown) =>
  ['child_safety_report', 'underage_report', 'report_threshold'].includes(String(reason));

export function mapReportDetail(row: Row): MeetReportDetail {
  const item = mapReportRow(row);
  const evidence = record(row['evidence']);
  const now = record(row['subject_now']);
  const until = now['suspended_until'];
  return {
    ...item,
    // The detail has no `held` of its own: a report's hold is on the profile it is about.
    held: isHeld(now['hold_reason']),
    reporterId: text(row['reporter_user_id']),
    subjectId: text(row['subject_user_id']),
    reporterCountry: text(row['reporter_country_code']),
    subjectCountry: text(row['subject_country_code']),
    details: text(row['details']),
    note: text(row['resolution_note']),
    resolvedBy: text(row['resolved_by']),
    evidence: mapEvidence(evidence['snapshot'], item.subjectKind),
    picturePaths: strings(evidence['media']),
    capturedAt: date(evidence['captured_at']),
    keptUntil: date(evidence['retain_until']),
    // Postgres writes a permanent ban's end as the word itself.
    suspendedUntil: until === 'infinity' ? 'permanent' : date(until),
    profileNow: mapProfileNow(now['profile_now']),
  };
}

/** What waits, as private.meet_case_content reads it now, not as it was when it was held. */
function waitingContent(
  kind: string,
  value: unknown,
): Pick<MeetWaitingItem, 'content' | 'visibility'> {
  if (value === null || value === undefined) return { visibility: 'gone' };
  const c = record(value);
  // Only our own copy of it is left.
  const gone = c['purged'] === true || c['removed'] === true;
  const seen = (shown: boolean) => (gone ? 'gone' : shown ? 'shown' : 'hidden');
  switch (kind) {
    case 'meet_profile':
      return {
        content: {
          kind: 'profile',
          firstName: text(c['first_name']),
          bio: text(c['bio']),
          prompts: [],
        },
        visibility: seen(c['text_moderation'] === 'clean'),
      };
    case 'meet_prompt':
      return {
        content: { kind: 'prompt', key: String(c['prompt_key'] ?? ''), answer: text(c['text']) },
        visibility: c['moderation'] === 'removed' ? 'gone' : seen(c['moderation'] === 'clean'),
      };
    case 'meet_photo': {
      const position = c['position'];
      return {
        content: {
          kind: 'photo',
          position: typeof position === 'number' ? position : undefined,
          refusedAsUnder18: false,
        },
        visibility: c['status'] === 'removed' ? 'gone' : seen(c['status'] === 'approved'),
      };
    }
    case 'meet_status':
      return {
        content: {
          kind: 'status',
          photo: c['kind'] === 'photo',
          body: text(c['text']),
          postedAt: date(c['posted_at']),
          refusedAsUnder18: false,
        },
        visibility:
          c['state'] === 'removed' || c['state'] === 'expired' ? 'gone' : seen(c['state'] === 'live'),
      };
    case 'meet_message':
      return {
        content: {
          kind: 'message',
          message: mapMessage({ kind: c['kind'], body: c['text'], at: c['sent_at'] }, 'kind', 'at'),
          before: [],
        },
        // The filter never keeps a chat message back: `hold` only asks for somebody to read it.
        visibility: seen(true),
      };
    case 'meet_game_answer':
      return {
        content: {
          kind: 'game_answer',
          gameKey: '',
          question: text(c['prompt']),
          answer: text(c['text']),
          answeredAt: date(c['answered_at']),
        },
        visibility: c['moderation'] === 'removed' ? 'gone' : seen(c['moderation'] === 'clean'),
      };
    default:
      return { content: { kind: 'unknown' }, visibility: 'hidden' };
  }
}

export function mapWaitingRow(row: Row): MeetWaitingItem {
  const kind = String(row['subject_kind'] ?? '');
  const context = record(row['context']);
  const label = record(context['photo_label']);
  const scan = label['scan'];
  const content = record(row['content']);
  return {
    caseId: String(row['case_id']),
    kind,
    priority: count(row['priority']),
    dueAt: date(row['sla_due_at']) ?? new Date(0),
    labels: strings(row['labels']),
    photoCheck:
      scan === 'flagged' || scan === 'unavailable'
        ? { result: scan, found: strings(label['found']), smallCopyOnly: label['thumb_only'] === true }
        : undefined,
    firstPhoto: context['first_photo'] === true,
    openReports: count(context['reports']),
    sameFileAccounts: count(context['same_picture_accounts']),
    accountId: text(context['author_user_id']),
    country: text(context['author_country_code']),
    ...waitingContent(kind, row['content']),
    picturePaths: strings([content['media_path'], content['thumb_path']]),
    held: isHeld(context['hold_reason']),
    profileNow: mapProfileNow(context['profile_now']),
  };
}

export function mapPerson(row: Row): MeetPerson {
  const eligibility = record(row['eligibility']);
  const profile = record(row['profile']);
  const age = eligibility['age'];
  const status = text(eligibility['status']);
  return {
    accountId: String(row['user_id']),
    country: text(row['country_code']),
    eligibility:
      status === undefined
        ? undefined
        : {
            status,
            method: text(eligibility['method']),
            age: typeof age === 'number' ? age : undefined,
          },
    profile:
      text(profile['id']) === undefined
        ? undefined
        : {
            status: text(profile['status']) ?? 'draft',
            discoverable: profile['discoverable'] === true,
            paused: profile['paused'] === true,
            holdReason: text(profile['hold_reason']),
            verified: profile['verified'] === true,
            createdAt: date(profile['created_at']) ?? new Date(0),
          },
    photos: counts(row['photos']).map(([key, n]) => ({ status: key, count: n })),
    reports: counts(row['reports_received']).map(([key, n]) => ({ reason: key, count: n })),
    recentReports: rows(row['recent_reports']).map((r) => ({
      id: String(r['report_id']),
      reason: text(r['reason_code']) ?? 'other',
      status: statusFromWire(r['status']),
      outcome: text(r['outcome']),
      createdAt: date(r['created_at']) ?? new Date(0),
    })),
    events: counts(row['safety_events_30d']).map(([key, n]) => ({ kind: key, count: n })),
    restrictions: rows(row['restrictions']).map((r) => ({
      scope: String(r['scope'] ?? ''),
      source: String(r['source'] ?? ''),
      reason: text(r['reason_code']),
      startsAt: date(r['starts_at']) ?? new Date(0),
      endsAt: date(r['ends_at']) ?? new Date(0),
      liftedAt: date(r['lifted_at']),
    })),
    suspensions: rows(row['suspensions']).map((s) => {
      const endsAt = date(s['ends_at']);
      return {
        id: String(s['id']),
        reason: text(s['reason_code']) ?? 'other',
        startsAt: date(s['starts_at']) ?? new Date(0),
        endsAt,
        // Asked for with an end date in the meantime; confirming it takes the end date away.
        banRequested: text(s['approval_id']) !== undefined && endsAt !== undefined,
        approvalId: text(s['approval_id']),
        liftedAt: date(s['lifted_at']),
        decidedBy: text(s['decided_by']),
        note: text(s['note']),
      };
    }),
    refusedPhotos: rows(row['refused_photos']).map((ph) => ({
      id: String(ph['photo_id']),
      status: text(ph['status']) ?? 'rejected',
      reason: text(ph['reason_code']) ?? 'other',
      decidedBy: text(ph['decided_by']),
      decidedAt: date(ph['decided_at']),
      picturePaths: strings([ph['media_path'], ph['thumb_path']]),
    })),
    staff: {},
  };
}

/** A pending `meet_ban` approval. `payload` is what admin_meet_suspend wrote into it. */
export function mapBanRequest(row: Row): MeetBanRequest {
  const payload = record(row['payload']);
  return {
    approvalId: String(row['id']),
    accountId: String(payload['user_id'] ?? ''),
    reason: text(payload['reason_code']) ?? 'other',
    requestedBy: String(row['requested_by'] ?? ''),
    requestedAt: date(row['created_at']) ?? new Date(0),
  };
}
