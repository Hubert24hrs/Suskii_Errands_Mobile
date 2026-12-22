// Unit tests for the Reports page's mappers. Run: npm test -w apps/web-admin
// The rows are shaped exactly as user_report_queue, moderation_queue and moderation_case_detail
// build them (supabase/migrations/20261222130100_meetup_reports.sql).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  mapCaseDetail,
  mapFoundItem,
  mapUserReport,
} from '../src/lib/supabase/userReportsMappers.ts';

const meetupRow = {
  report_id: 'report-1',
  kind: 'meetup',
  status: 'open',
  reason_code: 'child_safety',
  details: 'Children are asked to come alone.',
  created_at: '2026-12-22T09:00:00+00:00',
  child_safety: true,
  due_at: '2026-12-22T11:00:00+00:00',
  overdue: false,
  case_id: 'case-1',
  reports_on_case: 2,
  reporter_user_id: 'reporter-1',
  reporter_first_name: 'Ife',
  subject_user_id: 'host-1',
  subject_first_name: 'Musa',
  request_id: null,
  request_text: null,
  request_status: null,
  meetup_id: 'meetup-1',
  meetup_title: 'Free lessons',
  meetup_starts_at: '2026-12-23T09:00:00+00:00',
  meetup_status: 'published',
};

test('maps a report about a meet-up', () => {
  assert.deepEqual(mapUserReport(meetupRow), {
    id: 'report-1',
    kind: 'meetup',
    status: 'open',
    reason: 'child_safety',
    details: 'Children are asked to come alone.',
    createdAt: new Date('2026-12-22T09:00:00Z'),
    urgent: true,
    dueAt: new Date('2026-12-22T11:00:00Z'),
    caseId: 'case-1',
    reporterId: 'reporter-1',
    reporterName: 'Ife',
    subjectId: 'host-1',
    subjectName: 'Musa',
    errand: undefined,
    meetup: { title: 'Free lessons' },
  });
});

test('maps a report about an errand, which has no case', () => {
  const mapped = mapUserReport({
    ...meetupRow,
    kind: 'errand',
    status: 'reviewing',
    child_safety: false,
    case_id: null,
    request_id: 'request-1',
    request_text: 'Buy rice',
    request_status: 'agreed',
    meetup_id: null,
    meetup_title: null,
  });
  assert.equal(mapped.kind, 'errand');
  assert.equal(mapped.status, 'reviewing');
  assert.equal(mapped.urgent, false);
  assert.equal(mapped.caseId, undefined);
  assert.equal(mapped.meetup, undefined);
  assert.deepEqual(mapped.errand, { id: 'request-1', text: 'Buy rice', status: 'agreed' });
});

test('what was deleted since is empty, and is still a report', () => {
  const mapped = mapUserReport({
    ...meetupRow,
    details: null,
    reporter_user_id: null,
    reporter_first_name: null,
    subject_user_id: null,
    subject_first_name: null,
    meetup_id: null,
    meetup_title: null,
  });
  assert.equal(mapped.kind, 'meetup');
  for (const key of ['details', 'reporterId', 'reporterName', 'subjectId', 'subjectName', 'meetup']) {
    assert.equal(mapped[key], undefined, key);
  }
});

const caseRow = {
  id: 'case-9',
  subject_kind: 'request',
  subject_id: 'request-9',
  author_id: 'author-9',
  action: 'hold',
  labels: [
    { category: 'restricted_item', rule_key: 'stolen_goods', severity: 2 },
    { category: 'pii_exposure', rule_key: 'contact_in_text', severity: 1, field: 'landmark_note' },
  ],
  source: 'rules',
  status: 'open',
  reviewer_id: null,
  reviewed_at: null,
  created_at: '2026-12-22T08:00:00+00:00',
};
const FOUND = {
  caseId: 'case-9',
  kind: 'request',
  authorId: 'author-9',
  createdAt: new Date('2026-12-22T08:00:00Z'),
  source: 'rules',
  findings: [
    { rule: 'stolen_goods', category: 'restricted_item', reason: undefined, inPlaceNote: false },
    { rule: 'contact_in_text', category: 'pii_exposure', reason: undefined, inPlaceNote: true },
  ],
};

test('maps what the filter found, and says when it was in the note about the place', () => {
  assert.deepEqual(mapFoundItem(caseRow), FOUND);
});

test('a case opened by a report carries the reason somebody gave', () => {
  const mapped = mapFoundItem({
    ...caseRow,
    author_id: null,
    source: 'report',
    labels: [{ review: 'report', reason_code: 'child_safety', report_id: 'report-1' }],
  });
  assert.equal(mapped.authorId, undefined);
  assert.deepEqual(mapped.findings, [
    { rule: undefined, category: undefined, reason: 'child_safety', inPlaceNote: false },
  ]);
  assert.deepEqual(mapFoundItem({ ...caseRow, labels: null }).findings, []);
});

const detail = (subject_kind, content) =>
  mapCaseDetail({
    case_id: 'case-9',
    subject_kind,
    status: 'open',
    source: 'rules',
    labels: caseRow.labels,
    author_user_id: 'author-9',
    created_at: caseRow.created_at,
    reviewed_at: null,
    content,
    reports: [],
  });

test('maps a case with an errand, under the names the detail function uses', () => {
  assert.deepEqual(
    detail('request', {
      request_id: 'request-9',
      category_key: 'custom',
      custom_category_label: 'Police report',
      description: 'My phone was stolen.',
      status: 'published',
      created_at: '2026-12-22T07:00:00+00:00',
    }),
    {
      ...FOUND,
      content: {
        kind: 'request',
        id: 'request-9',
        label: 'Police report',
        text: 'My phone was stolen.',
        status: 'published',
      },
    },
  );
});

test('maps a message, a rating, a meet-up and a name', () => {
  assert.deepEqual(detail('message', { request_id: 'r', type: 'text', body: 'Pay me outside' }).content, {
    kind: 'message', errandId: 'r', text: 'Pay me outside',
  });
  assert.deepEqual(
    detail('rating', { request_id: 'r', stars: 4, tags: ['ratingTagSlow'], comment: null }).content,
    { kind: 'rating', errandId: 'r', stars: 4, tags: ['ratingTagSlow'], text: undefined },
  );
  assert.deepEqual(detail('rating', { request_id: 'r', stars: 4, tags: null }).content.tags, []);
  assert.deepEqual(
    detail('meetup', {
      meetup_id: 'm',
      title: 'Quiz night',
      description: null,
      topic: 'social',
      venue_name: 'Garden Hall',
      starts_at: '2026-12-24T18:00:00+00:00',
      ends_at: '2026-12-24T21:00:00+00:00',
      status: 'published',
      going: 11,
      host_first_name: 'Bola',
    }).content,
    {
      kind: 'meetup',
      title: 'Quiz night',
      text: undefined,
      venue: 'Garden Hall',
      startsAt: new Date('2026-12-24T18:00:00Z'),
      endsAt: new Date('2026-12-24T21:00:00Z'),
      status: 'published',
      going: 11,
      hostName: 'Bola',
    },
  );
  assert.deepEqual(detail('profile', { display_name: 'Ada' }).content, { kind: 'profile', name: 'Ada' });
});

test('something deleted while it waited, and a kind added later, each say so', () => {
  assert.deepEqual(detail('message', null).content, { kind: 'gone' });
  assert.deepEqual(detail('voice_room', { title: 'x' }).content, { kind: 'unknown' });
});
