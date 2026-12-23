// Unit tests for the Meet safety mappers. Run: npm test -w apps/web-admin
// The rows are shaped exactly as admin_meet_report_queue, admin_meet_report_detail,
// admin_meet_user_summary, admin_meet_moderation_queue and the functions behind them build them
// (supabase/migrations/20261126120300, 20261126120600 and 20261222130400).
import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  mapBanRequest,
  mapEvidence,
  mapPerson,
  mapReportDetail,
  mapReportRow,
  mapWaitingRow,
} from '../src/lib/supabase/meetSafetyMappers.ts';

const queueRow = {
  report_id: '0b6f2c7e-1111-4a8e-9a55-2d6f0e0c0001',
  origin: 'member',
  subject_kind: 'meet_message',
  subject_profile_id: '7d1c9a40-2222-4c1d-8b3e-5f0a9e0c0002',
  reason_code: 'child_safety',
  priority: 1,
  status: 'open',
  outcome: null,
  sla_due_at: '2026-12-22T11:00:00+00:00',
  overdue: false,
  case_id: '5a1c9a40-3333-4c1d-8b3e-5f0a9e0c0003',
  held: true,
  taken_by: null,
  taken_by_first_name: null,
  taken_at: null,
  created_at: '2026-12-22T09:00:00+00:00',
  resolved_at: null,
};

test('maps a queue row', () => {
  assert.deepEqual(mapReportRow(queueRow), {
    id: queueRow.report_id,
    origin: 'member',
    reason: 'child_safety',
    subjectKind: 'meet_message',
    status: 'open',
    outcome: undefined,
    dueAt: new Date('2026-12-22T11:00:00Z'),
    createdAt: new Date('2026-12-22T09:00:00Z'),
    resolvedAt: undefined,
    caseId: queueRow.case_id,
    held: true,
    taken: undefined,
  });
});

test('says who has a report, and since when', () => {
  const taken = {
    status: 'reviewing',
    taken_by: 'staff-1',
    taken_by_first_name: 'Bisi',
    taken_at: '2026-12-22T09:20:00+00:00',
  };
  const has = { accountId: 'staff-1', name: 'Bisi', at: new Date('2026-12-22T09:20:00Z') };
  assert.deepEqual(mapReportRow({ ...queueRow, ...taken }).taken, has);
  assert.deepEqual(mapReportDetail({ ...detailRow, ...taken }).taken, has);
  assert.deepEqual(mapReportRow({ ...queueRow, ...taken, taken_by_first_name: null }).taken, {
    ...has, name: undefined,
  });
});

test('a meet-up handed over by the Reports page keeps what was reported', () => {
  // As `meetup_report_to_meet` builds it: the copy the report kept, and what was decided about it.
  const snapshot = {
    kind: 'meetup',
    first_name: 'Musa',
    decision: 'upheld',
    decided_by: 'staff-1',
    report_id: 'report-1',
    meetup_id: 'meetup-1',
    title: 'Free lessons',
    description: 'Any class is welcome.',
    topic: 'study',
    venue_name: 'Unity Hostel',
    starts_at: '2026-12-24T09:00:00+00:00',
    ends_at: '2026-12-24T12:00:00+00:00',
    status: 'published',
    going: 6,
  };
  assert.deepEqual(mapEvidence(snapshot, 'meetup'), {
    kind: 'meetup',
    title: 'Free lessons',
    text: 'Any class is welcome.',
    venue: 'Unity Hostel',
    startsAt: new Date('2026-12-24T09:00:00Z'),
    endsAt: new Date('2026-12-24T12:00:00Z'),
    going: 6,
    firstName: 'Musa',
  });
  // Its host closed their account since.
  const { first_name: _, ...erased } = snapshot;
  assert.equal(mapEvidence(erased, 'meetup').firstName, undefined);
});

test('a status the console does not know stays in the open work instead of vanishing', () => {
  assert.equal(mapReportRow({ ...queueRow, status: 'something_new' }).status, 'open');
  for (const status of ['reviewing', 'escalated', 'actioned', 'dismissed']) {
    assert.equal(mapReportRow({ ...queueRow, status }).status, status);
  }
});

const detailRow = {
  report_id: queueRow.report_id,
  origin: 'member',
  reporter_user_id: 'reporter-account',
  reporter_country_code: 'NG',
  reporter_profile_id: 'reporter-profile',
  subject_user_id: 'subject-account',
  subject_country_code: 'RW',
  subject_profile_id: 'subject-profile',
  subject_kind: 'meet_photo',
  subject_id: 'photo-1',
  reason_code: 'sexual_content',
  details: 'Look at the third photo',
  priority: 2,
  status: 'reviewing',
  outcome: null,
  sla_due_at: '2026-12-23T09:00:00+00:00',
  created_at: '2026-12-22T09:00:00+00:00',
  resolved_at: null,
  resolution_note: null,
  case_id: queueRow.case_id,
  evidence: {
    snapshot: { kind: 'photo', photo_id: 'photo-1', position: 2, status: 'approved' },
    media: ['subject-profile/e/report/photo-1.jpg'],
    captured_at: '2026-12-22T09:00:01+00:00',
    retain_until: null,
  },
  subject_now: { profile_status: 'active', hold_reason: null, suspended_until: null },
};

test('maps the detail: both accounts, the picture paths and the reporter\'s words', () => {
  const report = mapReportDetail(detailRow);
  assert.equal(report.reporterId, 'reporter-account');
  assert.equal(report.subjectId, 'subject-account');
  assert.equal(report.reporterCountry, 'NG');
  assert.equal(report.subjectCountry, 'RW');
  assert.equal(report.details, 'Look at the third photo');
  assert.deepEqual(report.evidence, { kind: 'photo', position: 2, refusedAsUnder18: false });
  assert.deepEqual(report.picturePaths, ['subject-profile/e/report/photo-1.jpg']);
  assert.equal(report.capturedAt.toISOString(), '2026-12-22T09:00:01.000Z');
  assert.equal(report.keptUntil, undefined);
  assert.equal(report.suspendedUntil, undefined);
  assert.equal(report.held, false);
});

test('a suspension end, a permanent ban and a report\'s hold are read from the person as they are now', () => {
  const now = (more) => mapReportDetail({ ...detailRow, subject_now: { ...detailRow.subject_now, ...more } });
  assert.equal(
    now({ suspended_until: '2027-01-21T09:00:00+00:00' }).suspendedUntil.toISOString(),
    '2027-01-21T09:00:00.000Z',
  );
  assert.equal(now({ suspended_until: 'infinity' }).suspendedUntil, 'permanent');
  assert.equal(now({ hold_reason: 'underage_report' }).held, true);
  assert.equal(now({ hold_reason: 'report_threshold' }).held, true);
  // Closing a report does not end this one.
  assert.equal(now({ hold_reason: 'moderation' }).held, false);
});

test('a child safety report brings the whole profile as it is now, apart from what was saved', () => {
  const now = (profile_now) =>
    mapReportDetail({ ...detailRow, subject_now: { ...detailRow.subject_now, profile_now } });
  const report = now({
    snapshot: {
      kind: 'profile', first_name: 'Tari', bio: null, intent: 'love',
      prompts: [{ prompt_key: 'proud_of', answer: 'Twelve years at the same workshop' }],
      photos: [{ photo_id: 'photo-9', position: 0, status: 'approved' }],
    },
    media: ['subject-profile/p/photo-9.jpg'],
  });
  assert.deepEqual(report.profileNow, {
    profile: {
      kind: 'profile', firstName: 'Tari', bio: undefined, intent: 'love',
      prompts: [{ key: 'proud_of', answer: 'Twelve years at the same workshop' }], photoCount: 1,
    },
    picturePaths: ['subject-profile/p/photo-9.jpg'],
  });
  assert.deepEqual(report.picturePaths, ['subject-profile/e/report/photo-1.jpg']);
  // Any other report, a profile that was removed, and a server that does not send it yet.
  assert.equal(now(null).profileNow, undefined);
  assert.equal(mapReportDetail(detailRow).profileNow, undefined);
});

test('a closed report says who closed it', () => {
  assert.equal(mapReportDetail({ ...detailRow, resolved_by: 'staff-account' }).resolvedBy, 'staff-account');
  assert.equal(mapReportDetail({ ...detailRow, resolved_by: null }).resolvedBy, undefined);
});

test('a deleted account and a deleted picture list leave the rest readable', () => {
  const report = mapReportDetail({
    ...detailRow,
    subject_user_id: null,
    subject_country_code: null,
    reporter_user_id: null,
    reporter_country_code: null,
    evidence: { snapshot: detailRow.evidence.snapshot, media: null, captured_at: null, retain_until: null },
  });
  assert.equal(report.subjectId, undefined);
  assert.equal(report.reporterId, undefined);
  assert.equal(report.subjectCountry, undefined);
  assert.equal(report.reporterCountry, undefined);
  assert.deepEqual(report.picturePaths, []);
  assert.equal(report.evidence.kind, 'photo');
});

test('evidence that was deleted is told apart from a report that never had any', () => {
  assert.deepEqual(mapEvidence(null, 'meet_message'), { kind: 'erased' });
  assert.deepEqual(mapEvidence(null, 'none'), { kind: 'none' });
  assert.deepEqual(mapEvidence({ kind: 'none' }, 'none'), { kind: 'none' });
});

test('a message comes with what was said before it, in order, and with whose words they were', () => {
  const evidence = mapEvidence(
    {
      kind: 'message',
      message_id: 9,
      conversation_id: 'conversation-1',
      message_kind: 'text',
      body: 'Which year are you in?',
      sent_at: '2026-12-22T08:30:00+00:00',
      context: [
        { from: 'other', kind: 'system', body: null, at: '2026-12-22T08:00:00+00:00' },
        { from: 'other', kind: 'text', body: 'Fine, thank you.', at: '2026-12-22T08:20:00+00:00' },
        { from: 'subject', kind: 'text', body: 'Hello', at: '2026-12-22T08:10:00+00:00' },
      ],
    },
    'meet_message',
  );
  assert.equal(evidence.message.from, 'subject');
  assert.equal(evidence.message.body, 'Which year are you in?');
  assert.deepEqual(
    evidence.before.map((m) => [m.from, m.body]),
    // The line the app wrote is filed under the other person, who did not write it.
    [['suskii', undefined], ['subject', 'Hello'], ['other', 'Fine, thank you.']],
  );
});

test('a profile keeps its words and counts its photos', () => {
  assert.deepEqual(
    mapEvidence(
      {
        kind: 'profile',
        first_name: 'Keza',
        bio: null,
        intent: 'friendship',
        prompts: [
          { prompt_key: 'learning_now', answer: 'Chemistry' },
          { prompt_key: 'dream_job', answer: '' },
        ],
        photos: [
          { photo_id: 'a', position: 0, status: 'approved' },
          { photo_id: 'b', position: 1, status: 'pending_review' },
        ],
      },
      'meet_profile',
    ),
    {
      kind: 'profile',
      firstName: 'Keza',
      bio: undefined,
      intent: 'friendship',
      prompts: [{ key: 'learning_now', answer: 'Chemistry' }],
      photoCount: 2,
    },
  );
});

test('prompts, statuses, game answers and both under-18 decisions are read by kind', () => {
  assert.deepEqual(
    mapEvidence({ kind: 'prompt', prompt_id: 'p', prompt_key: 'sunday', answer: 'Sleep' }, 'meet_prompt'),
    { kind: 'prompt', key: 'sunday', answer: 'Sleep' },
  );
  assert.deepEqual(
    mapEvidence(
      {
        kind: 'status', status_id: 's', status_kind: 'photo', body: null, background_key: null,
        audience: 'matches', posted_at: '2026-12-22T08:00:00+00:00',
      },
      'meet_status',
    ),
    {
      kind: 'status', photo: true, body: undefined, audience: 'matches',
      postedAt: new Date('2026-12-22T08:00:00Z'), refusedAsUnder18: false,
    },
  );
  // private.meet_underage_status_review files this one by itself.
  assert.equal(
    mapEvidence(
      { kind: 'status', status_id: 's', status_kind: 'photo', decision: 'underage_appearance', decided_by: 'staff' },
      'meet_status',
    ).refusedAsUnder18,
    true,
  );
  assert.deepEqual(
    mapEvidence(
      {
        kind: 'game_answer', answer_id: 'a', round_id: 'r', conversation_id: 'c',
        game_key: 'daily_question', prompt_key: 'q', prompt: 'What made you smile?', text: 'You',
        answered_at: '2026-12-22T08:00:00+00:00',
      },
      'meet_game_answer',
    ),
    {
      kind: 'game_answer', gameKey: 'daily_question', question: 'What made you smile?',
      answer: 'You', answeredAt: new Date('2026-12-22T08:00:00Z'),
    },
  );
  assert.deepEqual(
    mapEvidence(
      { kind: 'photo', photo_id: 'p', position: 0, decision: 'underage_appearance', decided_by: 'x' },
      'meet_photo',
    ),
    { kind: 'photo', position: 0, refusedAsUnder18: true },
  );
  assert.deepEqual(
    mapEvidence(
      { kind: 'verification', verification_id: 'v', decision: 'underage_appearance', first_name: 'Ruth' },
      'meet_profile',
    ),
    { kind: 'verification', firstName: 'Ruth' },
  );
});

test('a kind the console does not know is named as such, never shown as stored', () => {
  assert.deepEqual(mapEvidence({ kind: 'reach', body: 'x' }, 'meet_reach'), { kind: 'unknown' });
  assert.deepEqual(mapEvidence('text', 'meet_message'), { kind: 'unknown' });
});

const personRow = {
  user_id: 'subject-account',
  country_code: 'RW',
  eligibility: { status: 'eligible', method: 'self_declared', age: 24, guidelines_version: '3' },
  profile: {
    id: 'subject-profile', status: 'active', discoverable: true, paused: false, hold_reason: null,
    text_moderation: 'clean', verified: true, created_at: '2026-11-01T09:00:00+00:00',
  },
  photos: { approved: 3, rejected: 1 },
  reports_received: { spam: 1, harassment: 2 },
  safety_events_30d: {},
  restrictions: [
    {
      scope: 'messages', source: 'moderator', reason_code: 'harassment',
      starts_at: '2026-12-01T09:00:00+00:00', ends_at: '2026-12-04T09:00:00+00:00', lifted_at: null,
    },
  ],
  suspensions: [
    {
      id: 'sus-2', reason_code: 'child_safety', starts_at: '2026-12-20T09:00:00+00:00',
      ends_at: '2027-12-20T09:00:00+00:00', approval_id: 'approval-1', lifted_at: null,
      decided_by: 'staff-1',
    },
    {
      id: 'sus-1', reason_code: 'ban_evasion', starts_at: '2026-12-10T09:00:00+00:00',
      ends_at: null, approval_id: 'approval-0', lifted_at: null, decided_by: 'staff-1',
    },
  ],
};

test('maps the person: age, what they are reported for most, and what was decided before', () => {
  const person = mapPerson(personRow);
  assert.equal(person.country, 'RW');
  assert.deepEqual(person.eligibility, { status: 'eligible', method: 'self_declared', age: 24 });
  assert.equal(person.profile.verified, true);
  assert.deepEqual(person.reports, [
    { reason: 'harassment', count: 2 },
    { reason: 'spam', count: 1 },
  ]);
  assert.deepEqual(person.events, []);
  assert.equal(person.restrictions[0].endsAt.toISOString(), '2026-12-04T09:00:00.000Z');
});

test('the latest reports come with what was decided, and a suspension with why', () => {
  const person = mapPerson({
    ...personRow,
    recent_reports: [
      {
        report_id: 'report-2', reason_code: 'harassment', status: 'reviewing', outcome: null,
        created_at: '2026-12-21T09:00:00+00:00',
      },
      {
        report_id: 'report-1', reason_code: 'spam', status: 'actioned', outcome: 'warned',
        created_at: '2026-12-01T09:00:00+00:00',
      },
    ],
    suspensions: [{ ...personRow.suspensions[0], note: 'Two members, the same words' }],
  });
  assert.deepEqual(person.recentReports, [
    {
      id: 'report-2', reason: 'harassment', status: 'reviewing', outcome: undefined,
      createdAt: new Date('2026-12-21T09:00:00Z'),
    },
    {
      id: 'report-1', reason: 'spam', status: 'actioned', outcome: 'warned',
      createdAt: new Date('2026-12-01T09:00:00Z'),
    },
  ]);
  assert.equal(person.suspensions[0].note, 'Two members, the same words');
  // A server that does not send them yet.
  assert.deepEqual(mapPerson(personRow).recentReports, []);
  assert.equal(mapPerson(personRow).suspensions[0].note, undefined);
});

test('a ban that waits for a second super admin still has an end; a confirmed one has none', () => {
  const [asked, confirmed] = mapPerson(personRow).suspensions;
  assert.equal(asked.banRequested, true);
  assert.equal(asked.endsAt.toISOString(), '2027-12-20T09:00:00.000Z');
  assert.equal(confirmed.banRequested, false);
  assert.equal(confirmed.endsAt, undefined);
  // Who may lift or sign it depends on both.
  assert.equal(asked.approvalId, 'approval-1');
  assert.equal(asked.decidedBy, 'staff-1');
});

test('a refused photo keeps its reason, who decided and, unless it was taken down, its files', () => {
  assert.deepEqual(mapPerson(personRow).refusedPhotos, []);
  const { refusedPhotos } = mapPerson({
    ...personRow,
    refused_photos: [
      {
        photo_id: 'photo-1', status: 'rejected', reason_code: 'contact_details',
        media_path: 'subject-profile/p/1.jpg', thumb_path: 'subject-profile/pt/1.jpg',
        decided_by: 'staff-1', decided_at: '2026-12-20T09:00:00+00:00',
      },
      {
        photo_id: 'photo-2', status: 'removed', reason_code: 'explicit',
        media_path: null, thumb_path: null, decided_by: null, decided_at: null,
      },
    ],
  });
  assert.deepEqual(refusedPhotos, [
    {
      id: 'photo-1', status: 'rejected', reason: 'contact_details', decidedBy: 'staff-1',
      decidedAt: new Date('2026-12-20T09:00:00Z'),
      picturePaths: ['subject-profile/p/1.jpg', 'subject-profile/pt/1.jpg'],
    },
    {
      id: 'photo-2', status: 'removed', reason: 'explicit', decidedBy: undefined,
      decidedAt: undefined, picturePaths: [],
    },
  ]);
});

test('a request for a permanent ban names the person and the reason from its payload', () => {
  assert.deepEqual(
    mapBanRequest({
      id: 'approval-1',
      payload: { user_id: 'subject-account', reason_code: 'ban_evasion' },
      requested_by: 'staff-1',
      created_at: '2026-12-21T09:00:00+00:00',
    }),
    {
      approvalId: 'approval-1',
      accountId: 'subject-account',
      reason: 'ban_evasion',
      requestedBy: 'staff-1',
      requestedAt: new Date('2026-12-21T09:00:00Z'),
    },
  );
});

test('somebody with no Meet profile and no age is still a person to read about', () => {
  const person = mapPerson({ ...personRow, country_code: null, eligibility: null, profile: null });
  assert.equal(person.country, undefined);
  assert.equal(person.eligibility, undefined);
  assert.equal(person.profile, undefined);
  assert.equal(person.suspensions.length, 2);
});

// ------------------------------------------------------------------- what waits for a decision

const waitingRow = {
  case_id: '5a1c9a40-3333-4c1d-8b3e-5f0a9e0c0004',
  subject_kind: 'meet_photo',
  subject_id: 'photo-1',
  priority: 3,
  labels: ['photo'],
  sla_due_at: '2026-12-22T21:00:00+00:00',
  author_profile_id: 'author-profile',
  content: {
    media_path: 'author-profile/p/photo-1.jpg',
    thumb_path: 'author-profile/pt/photo-1.jpg',
    status: 'pending_review',
    position: 0,
  },
  context: {
    profile_status: 'pending_review', hold_reason: null, source: 'automated', reports: 0,
    first_photo: true, opened_at: '2026-12-22T09:00:00+00:00', author_user_id: 'author-account',
    author_country_code: 'RW',
    photo_label: { review: 'photo', first_photo: true, scan: 'flagged', found: ['adult', 'racy'], thumb_only: true },
    same_picture_accounts: 2, profile_now: null,
  },
};
const waiting = (subject_kind, content, more = {}) =>
  mapWaitingRow({
    ...waitingRow, subject_kind, content, ...more,
    context: { ...waitingRow.context, photo_label: null, first_photo: false, same_picture_accounts: null, ...more.context },
  });

test('a waiting photo brings what the check found, both files and who else has the same one', () => {
  assert.deepEqual(mapWaitingRow(waitingRow), {
    caseId: waitingRow.case_id,
    kind: 'meet_photo',
    priority: 3,
    dueAt: new Date('2026-12-22T21:00:00Z'),
    labels: ['photo'],
    photoCheck: { result: 'flagged', found: ['adult', 'racy'], smallCopyOnly: true },
    firstPhoto: true,
    openReports: 0,
    sameFileAccounts: 2,
    accountId: 'author-account',
    country: 'RW',
    visibility: 'hidden',
    content: { kind: 'photo', position: 0, refusedAsUnder18: false },
    picturePaths: ['author-profile/p/photo-1.jpg', 'author-profile/pt/photo-1.jpg'],
    held: false,
    profileNow: undefined,
  });
});

test('what waits says whether its writer is hidden now', () => {
  const held = (hold_reason) =>
    waiting('meet_prompt', { text: 'x', moderation: 'held' }, { context: { hold_reason } }).held;
  assert.equal(held('underage_report'), true);
  assert.equal(held('child_safety_report'), true);
  assert.equal(held(null), false);
});

test('a photo no check wrote about claims no check, and one that failed says so', () => {
  const label = (photo_label) =>
    mapWaitingRow({ ...waitingRow, context: { ...waitingRow.context, photo_label } }).photoCheck;
  assert.equal(label({ review: 'photo', first_photo: true }), undefined);
  assert.deepEqual(label({ review: 'photo', scan: 'unavailable', reason: 'refused' }), {
    result: 'unavailable', found: [], smallCopyOnly: false,
  });
  // A server that does not send the label yet.
  assert.equal(label(undefined), undefined);
});

test('who can see it now is read from the content itself', () => {
  const seen = (kind, content) => waiting(kind, content).visibility;
  assert.equal(seen('meet_photo', { status: 'approved', media_path: 'x', position: 1 }), 'shown');
  assert.equal(seen('meet_photo', { status: 'removed', media_path: null, position: 1 }), 'gone');
  assert.equal(seen('meet_status', { kind: 'photo', state: 'live' }), 'shown');
  assert.equal(seen('meet_status', { kind: 'photo', state: 'pending_review' }), 'hidden');
  assert.equal(seen('meet_status', { kind: 'text', state: 'expired' }), 'gone');
  assert.equal(seen('meet_prompt', { prompt_key: 'sunday', text: 'x', moderation: 'held' }), 'hidden');
  assert.equal(seen('meet_prompt', { prompt_key: 'sunday', text: 'x', moderation: 'clean' }), 'shown');
  assert.equal(seen('meet_profile', { first_name: 'A', bio: 'x', text_moderation: 'held' }), 'hidden');
  assert.equal(seen('meet_game_answer', { text: 'x', moderation: 'held' }), 'hidden');
  // A held chat message was delivered. Only a removed or a purged one is out of sight.
  assert.equal(seen('meet_message', { text: 'x', kind: 'text', hold: true, removed: false }), 'shown');
  assert.equal(seen('meet_message', { text: 'x', kind: 'text', hold: true, removed: true }), 'gone');
  assert.equal(seen('meet_message', { text: 'x', hold: true, removed: false, purged: true }), 'gone');
});

test('each kind of waiting content is read as itself, and deleted content leaves the rest', () => {
  assert.deepEqual(
    waiting('meet_message', { text: 'I finish school in June', kind: 'text', sent_at: '2026-12-22T08:00:00+00:00' }).content,
    {
      kind: 'message',
      message: { from: 'subject', kind: 'text', body: 'I finish school in June', at: new Date('2026-12-22T08:00:00Z') },
      before: [],
    },
  );
  assert.deepEqual(waiting('meet_profile', { first_name: 'John', bio: 'Same name there' }).content, {
    kind: 'profile', firstName: 'John', bio: 'Same name there', prompts: [],
  });
  assert.deepEqual(waiting('meet_prompt', { prompt_key: 'sunday', text: 'Sleep' }).content, {
    kind: 'prompt', key: 'sunday', answer: 'Sleep',
  });
  const status = waiting('meet_status', {
    text: 'Hello', kind: 'photo', state: 'live', media_path: 'x/s/1.jpg', thumb_path: null,
    posted_at: '2026-12-22T08:00:00+00:00',
  });
  assert.deepEqual(status.content, {
    kind: 'status', photo: true, body: 'Hello', postedAt: new Date('2026-12-22T08:00:00Z'), refusedAsUnder18: false,
  });
  assert.deepEqual(status.picturePaths, ['x/s/1.jpg']);
  assert.deepEqual(
    waiting('meet_game_answer', { text: 'You', prompt: 'What made you smile?', prompt_key: 'q', moderation: 'held' }).content,
    { kind: 'game_answer', gameKey: '', question: 'What made you smile?', answer: 'You', answeredAt: undefined },
  );

  const deleted = waiting('meet_status', null, { context: { author_user_id: null } });
  assert.equal(deleted.content, undefined);
  assert.equal(deleted.visibility, 'gone');
  assert.deepEqual(deleted.picturePaths, []);
  assert.equal(deleted.accountId, undefined);
  assert.equal(waiting('meet_something_new', { text: 'x' }).content.kind, 'unknown');
});

test('somebody who may be under 18 brings their whole profile, and reported content its count', () => {
  const item = waiting('meet_message', { text: 'x', kind: 'text', hold: true, removed: false }, {
    priority: 1,
    labels: ['hold', 'underage'],
    context: {
      reports: 1,
      profile_now: {
        snapshot: { kind: 'profile', first_name: 'Amani', bio: null, intent: 'love', prompts: [], photos: [{}] },
        media: ['author-profile/p/1.jpg'],
      },
    },
  });
  assert.equal(item.openReports, 1);
  assert.equal(item.profileNow.profile.firstName, 'Amani');
  assert.deepEqual(item.profileNow.picturePaths, ['author-profile/p/1.jpg']);
});
