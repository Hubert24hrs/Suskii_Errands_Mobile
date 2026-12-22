// Backend rows <-> the Reports page. Pure and import-free at runtime (type imports only), so
// `node --test` can load it.

import type {
  CaseContent,
  CaseDetail,
  CaseFinding,
  FoundItem,
  TakenBy,
  UserReport,
} from '../../mocks/types';

type Row = Record<string, unknown>;

const text = (value: unknown): string | undefined =>
  typeof value === 'string' && value.trim() !== '' ? value : undefined;

const date = (value: unknown): Date => new Date(typeof value === 'string' ? value : 0);

const dateOrNone = (value: unknown): Date | undefined => (text(value) ? date(value) : undefined);

const rows = (value: unknown): Row[] => (Array.isArray(value) ? (value as Row[]) : []);

function mapTaken(row: Row): TakenBy | undefined {
  const accountId = text(row['taken_by']);
  return accountId
    ? { accountId, name: text(row['taken_by_first_name']), at: date(row['taken_at']) }
    : undefined;
}

/** One entry of user_report_queue. */
export function mapUserReport(row: Row): UserReport {
  const errandId = text(row['request_id']);
  const title = text(row['meetup_title']);
  return {
    id: String(row['report_id']),
    kind: row['kind'] === 'meetup' ? 'meetup' : 'errand',
    status: row['status'] === 'reviewing' ? 'reviewing' : 'open',
    reason: String(row['reason_code']),
    details: text(row['details']),
    createdAt: date(row['created_at']),
    urgent: row['child_safety'] === true,
    dueAt: date(row['due_at']),
    taken: mapTaken(row),
    escalatedAt: dateOrNone(row['escalated_at']),
    caseId: text(row['case_id']),
    reporterId: text(row['reporter_user_id']),
    reporterName: text(row['reporter_first_name']),
    reporterCountry: text(row['reporter_country_code']),
    subjectId: text(row['subject_user_id']),
    subjectName: text(row['subject_first_name']),
    subjectCountry: text(row['subject_country_code']),
    hidesSubject: row['held_subject'] === true && text(row['subject_user_id']) !== undefined,
    errand: errandId
      ? { id: errandId, text: text(row['request_text']), status: String(row['request_status']) }
      : undefined,
    meetup: title ? { title } : undefined,
  };
}

/** The filter's labels name a rule, a report's the reason somebody gave. */
function mapFindings(labels: unknown): CaseFinding[] {
  return rows(labels).map((label) => ({
    rule: text(label['rule_key']),
    category: text(label['category']),
    reason: text(label['reason_code']),
    inPlaceNote: label['field'] === 'landmark_note',
  }));
}

/** One row of moderation_queue. */
export function mapFoundItem(row: Row): FoundItem {
  return {
    caseId: String(row['id']),
    kind: String(row['subject_kind']),
    authorId: text(row['author_id']),
    createdAt: date(row['created_at']),
    source: String(row['source']),
    findings: mapFindings(row['labels']),
  };
}

function mapContent(kind: string, value: unknown): CaseContent {
  if (value === null || value === undefined) return { kind: 'gone' };
  const row = value as Row;
  switch (kind) {
    case 'request':
      return {
        kind,
        id: String(row['request_id']),
        label: text(row['custom_category_label']),
        text: text(row['description']),
        status: String(row['status']),
      };
    case 'message':
      return { kind, errandId: text(row['request_id']), text: text(row['body']) };
    case 'rating':
      return {
        kind,
        errandId: text(row['request_id']),
        stars: Number(row['stars']),
        tags: Array.isArray(row['tags']) ? row['tags'].map(String) : [],
        text: text(row['comment']),
      };
    case 'meetup':
      return {
        kind,
        title: String(row['title'] ?? ''),
        text: text(row['description']),
        venue: String(row['venue_name'] ?? ''),
        startsAt: date(row['starts_at']),
        endsAt: date(row['ends_at']),
        status: String(row['status']),
        going: Number(row['going'] ?? 0),
        hostName: text(row['host_first_name']),
        erased: row['erased'] === true,
      };
    case 'profile':
      return { kind, name: text(row['display_name']) };
    default:
      return { kind: 'unknown' };
  }
}

/** moderation_case_detail, which names some of what moderation_queue does otherwise. */
export function mapCaseDetail(row: Row): CaseDetail {
  const kind = String(row['subject_kind']);
  return {
    caseId: String(row['case_id']),
    kind,
    authorId: text(row['author_user_id']),
    authorCountry: text(row['author_country_code']),
    createdAt: date(row['created_at']),
    source: String(row['source']),
    findings: mapFindings(row['labels']),
    takenDown: row['status'] === 'upheld',
    content: mapContent(kind, row['content']),
  };
}
