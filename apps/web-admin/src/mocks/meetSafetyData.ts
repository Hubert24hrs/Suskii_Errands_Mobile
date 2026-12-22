// Demo data for the Meet safety page: one of everything the page can show. Every person is
// invented, and the child safety and under-18 ones say nothing worse than a school year.

import type {
  MeetEvidence,
  MeetPersonReport,
  MeetPersonSuspension,
  MeetRefusedPhoto,
  MeetReportOutcome,
  MeetReportReason,
  MeetReportStatus,
  MeetReportSubjectKind,
  MeetWaitingItem,
  TakenBy,
} from './types';

export interface MockMeetRestriction {
  scope: 'messages' | 'new_conversations';
  source: 'moderator' | 'auto_contact';
  reason?: string;
  startsAt: Date;
  endsAt: Date;
}

export interface MockMeetPicture {
  path: string;
  /** A picture that is not copied yet comes back unsigned, as it does from storage. */
  ready: boolean;
}

export type MockMeetSuspension = Omit<MeetPersonSuspension, 'banRequested'>;

export interface MockMeetRefusedPhoto extends Omit<MeetRefusedPhoto, 'picturePaths'> {
  pictures: MockMeetPicture[];
}

/** An `approvals` row of the kind `meet_ban`. */
export interface MockMeetBan {
  approvalId: string;
  suspensionId: string;
  accountId: string;
  reason: string;
  requestedBy: string;
  requestedAt: Date;
  status: 'pending' | 'approved' | 'cancelled';
}

export interface MockMeetPerson {
  accountId: string;
  country: string;
  age: number;
  ageMethod: 'self_declared' | 'age_signal' | 'support_corrected';
  /** Somebody refused as under 18 never got as far as a profile. */
  refusedAsUnder18: boolean;
  profileStatus: string;
  verified: boolean;
  joinedAt: Date;
  holdReason?: string;
  photos: Record<string, number>;
  /** Closed reports that are not in the demo's own list. */
  olderReports: MeetPersonReport[];
  events: Record<string, number>;
  restrictions: MockMeetRestriction[];
  suspensions: MockMeetSuspension[];
  refusedPhotos: MockMeetRefusedPhoto[];
  /** What a child safety or under-18 report about them shows beside its evidence. */
  profileNow?: { profile: MeetEvidence; pictures: MockMeetPicture[] };
}

export interface MockMeetReport {
  id: string;
  origin: 'member' | 'system';
  reason: MeetReportReason;
  subjectKind: MeetReportSubjectKind;
  status: MeetReportStatus;
  outcome?: MeetReportOutcome;
  createdAt: Date;
  dueAt: Date;
  resolvedAt?: Date;
  caseId?: string;
  caseOpen?: boolean;
  held: boolean;
  taken?: TakenBy;
  country: string;
  reporterId?: string;
  subjectId?: string;
  details?: string;
  note?: string;
  resolvedBy?: string;
  evidence: MeetEvidence;
  pictures: MockMeetPicture[];
  /**
   * The first attempt to close it fails: `refused` before anything is written, so the page's
   * "suspended, but the report is still open" can be seen; `unheard` after, as when an answer is lost.
   */
  closeFailsOnce?: 'refused' | 'unheard';
}

/** Waiting without a report behind it. Reported content waits as its report's own case. */
export interface MockMeetWaiting
  extends Omit<MeetWaitingItem, 'picturePaths' | 'openReports' | 'held' | 'profileNow'> {
  country: string;
  open: boolean;
  pictures: MockMeetPicture[];
}

export interface MockMeetSafetyData {
  people: Record<string, MockMeetPerson>;
  reports: Record<string, MockMeetReport>;
  waiting: Record<string, MockMeetWaiting>;
  bans: Record<string, MockMeetBan>;
}

const HOUR = 3_600_000;
const DAY = 24 * HOUR;

export function createMeetSafetyData(now: Date): MockMeetSafetyData {
  const at = (ms: number) => new Date(now.getTime() + ms);

  const person = (
    accountId: string,
    country: string,
    age: number,
    more: Partial<MockMeetPerson> = {},
  ): MockMeetPerson => ({
    accountId,
    country,
    age,
    ageMethod: 'self_declared',
    refusedAsUnder18: false,
    profileStatus: 'active',
    verified: false,
    joinedAt: at(-40 * DAY),
    photos: { approved: 3 },
    olderReports: [],
    events: {},
    restrictions: [],
    suspensions: [],
    refusedPhotos: [],
    ...more,
  });

  const people = [
    person('macc-tari', 'NG', 31, {
      holdReason: 'child_safety_report',
      verified: true,
      photos: { approved: 2 },
      profileNow: {
        profile: {
          kind: 'profile',
          firstName: 'Tari',
          bio: 'Football on Sundays, good company the rest of the week.',
          intent: 'love',
          prompts: [{ key: 'proud_of', answer: 'Twelve years at the same workshop' }],
          photoCount: 2,
        },
        pictures: [
          { path: 'mprof-tari/p/1.jpg', ready: true },
          { path: 'mprof-tari/p/2.jpg', ready: true },
        ],
      },
    }),
    // Took the school year off the profile after somebody reported it.
    person('macc-keza', 'RW', 19, {
      holdReason: 'underage_report',
      photos: { approved: 2 },
      profileNow: {
        profile: {
          kind: 'profile',
          firstName: 'Keza',
          bio: 'I love volleyball and drawing.',
          intent: 'friendship',
          prompts: [],
          photoCount: 2,
        },
        pictures: [
          { path: 'mprof-keza/p/1.jpg', ready: true },
          { path: 'mprof-keza/p/2.jpg', ready: true },
        ],
      },
    }),
    person('macc-bayo', 'NG', 27, {
      olderReports: [
        {
          id: 'mrep-90',
          reason: 'spam',
          status: 'dismissed',
          outcome: 'dismissed',
          createdAt: at(-36 * DAY),
        },
        {
          id: 'mrep-91',
          reason: 'harassment',
          status: 'actioned',
          outcome: 'warned',
          createdAt: at(-21 * DAY),
        },
      ],
      events: { contact_blocked: 4, rate_limited: 2 },
      restrictions: [
        {
          scope: 'messages',
          source: 'auto_contact',
          startsAt: at(-20 * DAY),
          endsAt: at(-19 * DAY),
        },
      ],
    }),
    person('macc-eric', 'RW', 25, {
      photos: { approved: 4, pending_review: 1, rejected: 1, removed: 1 },
      refusedPhotos: [
        {
          id: 'mph-1',
          status: 'rejected',
          reason: 'contact_details',
          decidedBy: 'admin-bisi',
          decidedAt: at(-3 * DAY),
          pictures: [
            { path: 'mprof-eric/p/5.jpg', ready: true },
            { path: 'mprof-eric/pt/5.jpg', ready: true },
          ],
        },
        // Taken down after it had been shown, so its files are gone.
        {
          id: 'mph-2',
          status: 'removed',
          reason: 'explicit',
          decidedBy: 'admin-amina',
          decidedAt: at(-10 * DAY),
          pictures: [],
        },
      ],
    }),
    person('macc-sade', 'NG', 34, { events: { solicitation_blocked: 3 } }),
    person('macc-musa', 'NG', 29),
    person('macc-ify', 'NG', 23, { ageMethod: 'support_corrected' }),
    person('macc-femi', 'NG', 41),
    person('macc-aline', 'RW', 22),
    person('macc-jude', 'NG', 26, {
      suspensions: [
        {
          id: 'msus-1',
          reason: 'harassment',
          startsAt: at(-2 * HOUR),
          endsAt: at(14 * DAY),
          decidedBy: 'admin-bisi',
          note: 'Kept writing to two people who had said no.',
        },
      ],
    }),
    person('macc-dayo', 'NG', 38, {
      olderReports: [
        {
          id: 'mrep-92',
          reason: 'asking_for_gifts',
          status: 'actioned',
          outcome: 'suspended',
          createdAt: at(-39 * DAY),
        },
      ],
      suspensions: [
        {
          id: 'msus-3',
          reason: 'solicitation',
          startsAt: at(-38 * DAY),
          endsAt: at(-8 * DAY),
          decidedBy: 'admin-amina',
        },
        {
          id: 'msus-2',
          reason: 'solicitation',
          startsAt: at(-DAY),
          endsAt: at(29 * DAY),
          decidedBy: 'admin-bisi',
        },
      ],
    }),
    person('macc-ruth', 'NG', 20, { holdReason: 'underage_report', ageMethod: 'age_signal' }),
    person('macc-kola', 'NG', 30),
    person('macc-tunde', 'NG', 37, { holdReason: 'child_safety_report' }),
    // A super admin who is not in the demo asked for this ban, so the one who is can sign it.
    person('macc-nelo', 'NG', 36, {
      olderReports: [
        {
          id: 'mrep-93',
          reason: 'fake_or_impersonation',
          status: 'actioned',
          outcome: 'suspended',
          createdAt: at(-27 * HOUR),
        },
      ],
      suspensions: [
        {
          id: 'msus-4',
          reason: 'ban_evasion',
          startsAt: at(-26 * HOUR),
          endsAt: at(364 * DAY - 2 * HOUR),
          approvalId: 'mban-1',
          decidedBy: 'admin-elsewhere',
          note: 'The same photos and phone as an account that was banned in October.',
        },
        // Lifted after an appeal.
        {
          id: 'msus-6',
          reason: 'harassment',
          startsAt: at(-90 * DAY),
          endsAt: at(-83 * DAY),
          liftedAt: at(-89 * DAY),
          decidedBy: 'admin-bisi',
        },
      ],
    }),
    // A moderator asked for this ban. Nobody signed it, and the 30 days it came with are over.
    person('macc-bola', 'NG', 19, {
      olderReports: [
        {
          id: 'mrep-94',
          reason: 'underage',
          status: 'actioned',
          outcome: 'suspended',
          createdAt: at(-36 * DAY),
        },
      ],
      suspensions: [
        {
          id: 'msus-7',
          reason: 'underage',
          startsAt: at(-35 * DAY),
          endsAt: at(-5 * DAY),
          approvalId: 'mban-3',
          decidedBy: 'admin-bisi',
          note: 'Wrote which class they are in. No proof of age yet.',
        },
      ],
    }),
    person('macc-yemi', 'RW', 40, {
      suspensions: [
        {
          id: 'msus-5',
          reason: 'child_safety',
          startsAt: at(-60 * DAY),
          approvalId: 'mban-2',
          decidedBy: 'admin-amina',
        },
      ],
    }),
    person('macc-gift', 'NG', 0, { refusedAsUnder18: true, photos: {} }),
    // In the Directory too, where the others are not.
    person('mu-2', 'NG', 29),
    // The people behind what waits for a decision.
    person('macc-amani', 'RW', 18, {
      photos: { approved: 1 },
      profileNow: {
        profile: {
          kind: 'profile',
          firstName: 'Amani',
          bio: 'Basketball and comics.',
          intent: 'friendship',
          prompts: [],
          photoCount: 1,
        },
        pictures: [{ path: 'mprof-amani/p/1.jpg', ready: true }],
      },
    }),
    person('macc-lola', 'NG', 24, { profileStatus: 'pending_review', photos: { pending_review: 1 } }),
    person('macc-seun', 'NG', 33, { photos: { approved: 3, pending_review: 1 } }),
    person('macc-divine', 'RW', 28, { photos: { approved: 1, pending_review: 1 } }),
    person('macc-hope', 'NG', 21),
    person('macc-john', 'NG', 45, { photos: { approved: 1, pending_review: 1 } }),
  ];

  const report = (
    id: string,
    more: Partial<MockMeetReport> &
      Pick<MockMeetReport, 'reason' | 'subjectKind' | 'evidence' | 'createdAt' | 'dueAt'>,
  ): MockMeetReport => ({
    id,
    origin: 'member',
    status: 'open',
    held: false,
    country: 'NG',
    reporterId: 'macc-reporter',
    pictures: [],
    ...more,
  });

  const reports = [
    // Open.
    report('mrep-01', {
      reason: 'child_safety',
      subjectKind: 'meet_message',
      subjectId: 'macc-tari',
      createdAt: at(-40 * 60_000),
      dueAt: at(80 * 60_000 + 30_000),
      held: true,
      caseId: 'mcase-01',
      caseOpen: true,
      details: 'I think this person writes to school children.',
      evidence: {
        kind: 'message',
        message: {
          from: 'subject',
          kind: 'text',
          body: 'Which year are you in at school?',
          at: at(-50 * 60_000),
        },
        before: [
          { from: 'suskii', kind: 'system', at: at(-3 * HOUR) },
          { from: 'subject', kind: 'text', body: 'Hello, how was your day?', at: at(-2 * HOUR) },
          { from: 'other', kind: 'text', body: 'Fine, thank you.', at: at(-70 * 60_000) },
        ],
      },
    }),
    report('mrep-02', {
      reason: 'underage',
      subjectKind: 'meet_profile',
      subjectId: 'macc-keza',
      country: 'RW',
      createdAt: at(-5 * HOUR),
      dueAt: at(-3 * HOUR - 10 * 60_000),
      held: true,
      details: 'The profile says which school year she is in.',
      evidence: {
        kind: 'profile',
        firstName: 'Keza',
        bio: 'Senior 4. I love volleyball and drawing.',
        intent: 'friendship',
        prompts: [{ key: 'learning_now', answer: 'Chemistry, for my exams' }],
        photoCount: 2,
      },
      pictures: [
        { path: 'mprof-keza/e/mrep-02/1.jpg', ready: true },
        { path: 'mprof-keza/e/mrep-02/2.jpg', ready: false },
      ],
    }),
    report('mrep-03', {
      reason: 'child_safety',
      subjectKind: 'none',
      createdAt: at(-20 * 60_000),
      dueAt: at(100 * 60_000 + 30_000),
      details: 'Someone I met here asked me about my little brother. I have already blocked them.',
      evidence: { kind: 'none' },
    }),
    report('mrep-04', {
      origin: 'system',
      reporterId: undefined,
      reason: 'underage',
      subjectKind: 'meet_profile',
      subjectId: 'macc-ruth',
      createdAt: at(-30 * 60_000),
      dueAt: at(90 * 60_000 + 30_000),
      held: true,
      evidence: { kind: 'verification', firstName: 'Ruth' },
    }),
    report('mrep-05', {
      reason: 'harassment',
      subjectKind: 'meet_message',
      subjectId: 'macc-bayo',
      createdAt: at(-6 * HOUR),
      dueAt: at(18 * HOUR),
      caseId: 'mcase-05',
      caseOpen: true,
      details: 'He keeps writing after I said no.',
      evidence: {
        kind: 'message',
        message: {
          from: 'subject',
          kind: 'text',
          body: 'Answer me. I know which market you go to.',
          at: at(-7 * HOUR),
        },
        before: [
          { from: 'subject', kind: 'text', body: 'Are you free tonight?', at: at(-9 * HOUR) },
          { from: 'other', kind: 'text', body: 'No, please stop writing to me.', at: at(-8 * HOUR) },
          { from: 'subject', kind: 'flirt', at: at(-7.5 * HOUR) },
        ],
      },
    }),
    report('mrep-06', {
      reason: 'sexual_content',
      subjectKind: 'meet_photo',
      subjectId: 'macc-eric',
      country: 'RW',
      createdAt: at(-9 * HOUR),
      dueAt: at(15 * HOUR),
      caseId: 'mcase-06',
      caseOpen: true,
      evidence: { kind: 'photo', position: 2, refusedAsUnder18: false },
      pictures: [{ path: 'mprof-eric/e/mrep-06/3.jpg', ready: true }],
    }),
    report('mrep-07', {
      reason: 'asking_for_gifts',
      subjectKind: 'meet_message',
      subjectId: 'macc-sade',
      createdAt: at(-10 * HOUR),
      dueAt: at(14 * HOUR),
      caseId: 'mcase-07',
      caseOpen: true,
      details: 'She asked me for airtime on the first day.',
      evidence: {
        kind: 'message',
        message: {
          from: 'subject',
          kind: 'text',
          body: 'Can you send me airtime before we talk more?',
          at: at(-11 * HOUR),
        },
        before: [],
      },
    }),
    report('mrep-08', {
      reason: 'fake_or_impersonation',
      subjectKind: 'meet_profile',
      subjectId: 'macc-musa',
      createdAt: at(-12 * HOUR),
      dueAt: at(12 * HOUR),
      details: 'These are photos of a singer.',
      evidence: {
        kind: 'profile',
        firstName: 'Musa',
        bio: 'Here to make friends.',
        intent: 'open',
        prompts: [{ key: 'favourite_song', answer: 'Mine, of course' }],
        photoCount: 1,
      },
      pictures: [{ path: 'mprof-musa/e/mrep-08/1.jpg', ready: true }],
      closeFailsOnce: 'unheard',
    }),
    report('mrep-09', {
      reason: 'contact_sharing',
      subjectKind: 'meet_prompt',
      subjectId: 'macc-ify',
      createdAt: at(-13 * HOUR),
      dueAt: at(11 * HOUR),
      caseId: 'mcase-09',
      caseOpen: true,
      evidence: { kind: 'prompt', key: 'perfect_weekend', answer: 'Find me on the other app, same name' },
    }),
    report('mrep-10', {
      reason: 'spam',
      subjectKind: 'meet_status',
      subjectId: 'macc-femi',
      createdAt: at(-14 * HOUR),
      dueAt: at(10 * HOUR),
      caseId: 'mcase-10',
      caseOpen: true,
      evidence: {
        kind: 'status',
        photo: false,
        body: 'Cheap phones this week only. Ask me how.',
        audience: 'matches',
        postedAt: at(-15 * HOUR),
        refusedAsUnder18: false,
      },
    }),
    report('mrep-11', {
      reason: 'hate',
      subjectKind: 'meet_game_answer',
      subjectId: 'macc-aline',
      country: 'RW',
      createdAt: at(-15 * HOUR),
      dueAt: at(9 * HOUR),
      caseId: 'mcase-11',
      caseOpen: true,
      evidence: {
        kind: 'game_answer',
        gameKey: 'light_truth_or_dare',
        question: 'Truth: what is the last thing you cooked?',
        answer: 'Not what you people eat',
        answeredAt: at(-16 * HOUR),
      },
    }),
    // Already suspended, so all that is left is to close it.
    report('mrep-12', {
      reason: 'harassment',
      subjectKind: 'meet_profile',
      subjectId: 'macc-jude',
      createdAt: at(-20 * HOUR),
      dueAt: at(4 * HOUR),
      evidence: { kind: 'profile', firstName: 'Jude', prompts: [], photoCount: 0 },
    }),
    report('mrep-13', {
      reason: 'offline_safety',
      subjectKind: 'meet_profile',
      subjectId: 'macc-kola',
      createdAt: at(-21 * HOUR),
      dueAt: at(3 * HOUR),
      details: 'He followed me to my bus stop after we met.',
      evidence: { kind: 'profile', firstName: 'Kola', prompts: [], photoCount: 0 },
      closeFailsOnce: 'refused',
    }),
    // Sent by the signed-in super admin, so somebody else decides it.
    report('mrep-14', {
      reason: 'other',
      subjectKind: 'meet_profile',
      subjectId: 'macc-femi',
      reporterId: 'admin-amina',
      createdAt: at(-22 * HOUR),
      dueAt: at(2 * HOUR + 30_000),
      details: 'Seen while testing.',
      evidence: { kind: 'profile', firstName: 'Femi', prompts: [], photoCount: 0 },
    }),
    // The account was deleted after the report.
    report('mrep-15', {
      reason: 'spam',
      subjectKind: 'meet_message',
      createdAt: at(-23 * HOUR),
      dueAt: at(HOUR + 30_000),
      caseId: 'mcase-15',
      caseOpen: true,
      evidence: {
        kind: 'message',
        message: { from: 'subject', kind: 'text', body: 'Join my group today', at: at(-24 * HOUR) },
        before: [],
      },
    }),
    // Support took this meet-up down on the Reports page, and cannot suspend its host there.
    report('mrep-16', {
      origin: 'system',
      reporterId: undefined,
      reason: 'child_safety',
      subjectKind: 'meetup',
      subjectId: 'macc-tunde',
      createdAt: at(-10 * 60_000),
      dueAt: at(110 * 60_000 + 30_000),
      held: true,
      details: 'He asked which school the children go to.\n\nNo parents allowed, it says.',
      evidence: {
        kind: 'meetup',
        title: 'Swimming for children',
        text: 'Drop them at the gate. Parents wait outside.',
        venue: 'Community pool, Yaba',
        startsAt: at(2 * DAY),
        endsAt: at(2 * DAY + 3 * HOUR),
        going: 4,
        firstName: 'Tunde',
      },
    }),
    // Taken, and escalated.
    report('mrep-20', {
      status: 'reviewing',
      taken: { accountId: 'admin-bisi', name: 'Bisi', at: at(-3 * HOUR) },
      reason: 'threat_or_violence',
      subjectKind: 'meet_message',
      subjectId: 'macc-bayo',
      createdAt: at(-4 * HOUR),
      dueAt: at(20 * HOUR),
      caseId: 'mcase-20',
      caseOpen: true,
      evidence: {
        kind: 'message',
        message: { from: 'subject', kind: 'text', body: 'You will regret this.', at: at(-5 * HOUR) },
        before: [],
      },
    }),
    report('mrep-21', {
      status: 'escalated',
      taken: { accountId: 'admin-bisi', name: 'Bisi', at: at(-25 * HOUR) },
      outcome: 'escalated',
      reason: 'scam_or_money_request',
      subjectKind: 'meet_message',
      subjectId: 'macc-dayo',
      createdAt: at(-26 * HOUR),
      dueAt: at(-2 * HOUR),
      caseId: 'mcase-21',
      caseOpen: true,
      note: 'Second report for the same thing. Suspended for 30 days, please close it.',
      evidence: {
        kind: 'message',
        message: {
          from: 'subject',
          kind: 'text',
          body: 'My card is blocked. Send it to my friend and I will pay you back.',
          at: at(-27 * HOUR),
        },
        before: [],
      },
    }),
    // Closed.
    report('mrep-30', {
      status: 'dismissed',
      outcome: 'dismissed',
      reason: 'underage',
      subjectKind: 'meet_profile',
      subjectId: 'macc-aline',
      country: 'RW',
      createdAt: at(-4 * DAY),
      dueAt: at(-4 * DAY + 2 * HOUR),
      resolvedAt: at(-4 * DAY + HOUR),
      resolvedBy: 'admin-bisi',
      note: 'Clearly an adult: graduation photo and ten years at the same job.',
      evidence: { kind: 'profile', firstName: 'Aline', prompts: [], photoCount: 0 },
    }),
    report('mrep-31', {
      status: 'actioned',
      outcome: 'warned',
      reason: 'harassment',
      subjectKind: 'meet_message',
      subjectId: 'macc-femi',
      createdAt: at(-3 * DAY),
      dueAt: at(-2 * DAY),
      resolvedAt: at(-2.5 * DAY),
      resolvedBy: 'admin-amina',
      caseId: 'mcase-31',
      // A warning leaves the message where it is, so it waits for a decision of its own.
      caseOpen: true,
      evidence: {
        kind: 'message',
        message: { from: 'subject', kind: 'text', body: 'You are so boring.', at: at(-3 * DAY) },
        before: [],
      },
    }),
    // Closed so long ago that its evidence is gone.
    report('mrep-32', {
      status: 'actioned',
      outcome: 'suspended',
      reason: 'sexual_content',
      subjectKind: 'meet_photo',
      createdAt: at(-120 * DAY),
      dueAt: at(-119 * DAY),
      resolvedAt: at(-119.5 * DAY),
      resolvedBy: 'admin-amina',
      evidence: { kind: 'erased' },
    }),
  ];

  const item = (
    caseId: string,
    kind: MockMeetWaiting['kind'],
    accountId: string,
    more: Partial<MockMeetWaiting> &
      Pick<MockMeetWaiting, 'priority' | 'dueAt' | 'labels' | 'visibility'>,
  ): MockMeetWaiting => ({
    caseId,
    kind,
    accountId,
    country: 'NG',
    open: true,
    firstPhoto: false,
    sameFileAccounts: 0,
    pictures: [],
    ...more,
  });
  const both = (name: string): MockMeetPicture[] => [
    { path: `mprof-${name}/p/1.jpg`, ready: true },
    { path: `mprof-${name}/pt/1.jpg`, ready: true },
  ];

  const waiting = [
    // A chat message is delivered at once. The filter only asks for somebody to read it.
    item('mwait-01', 'meet_message', 'macc-amani', {
      priority: 1,
      dueAt: at(50 * 60_000 + 30_000),
      labels: ['hold', 'underage'],
      visibility: 'shown',
      country: 'RW',
      content: {
        kind: 'message',
        message: {
          from: 'subject',
          kind: 'text',
          body: 'I finish Senior 5 next year.',
          at: at(-70 * 60_000),
        },
        before: [],
      },
    }),
    item('mwait-02', 'meet_photo', 'macc-lola', {
      priority: 3,
      dueAt: at(-25 * 60_000),
      labels: ['photo'],
      photoCheck: { result: 'flagged', found: ['adult', 'racy'], smallCopyOnly: false },
      firstPhoto: true,
      visibility: 'hidden',
      content: { kind: 'photo', position: 0, refusedAsUnder18: false },
      pictures: both('lola'),
    }),
    item('mwait-03', 'meet_photo', 'macc-seun', {
      priority: 3,
      dueAt: at(4 * HOUR + 30_000),
      labels: ['photo'],
      photoCheck: { result: 'flagged', found: ['violence'], smallCopyOnly: true },
      visibility: 'hidden',
      content: { kind: 'photo', position: 3, refusedAsUnder18: false },
      pictures: both('seun'),
    }),
    item('mwait-04', 'meet_photo', 'macc-divine', {
      priority: 4,
      dueAt: at(6 * HOUR + 30_000),
      labels: ['photo'],
      photoCheck: { result: 'unavailable', found: [], smallCopyOnly: false },
      sameFileAccounts: 1,
      visibility: 'hidden',
      country: 'RW',
      content: { kind: 'photo', position: 1, refusedAsUnder18: false },
      pictures: both('divine'),
    }),
    // Its words are held as well as its picture.
    item('mwait-05', 'meet_status', 'macc-hope', {
      priority: 4,
      dueAt: at(7 * HOUR + 30_000),
      labels: ['contact', 'photo', 'text'],
      visibility: 'hidden',
      content: {
        kind: 'status',
        photo: true,
        body: 'New number, ask me for it',
        postedAt: at(-5 * HOUR),
        refusedAsUnder18: false,
      },
      pictures: [
        { path: 'mprof-hope/s/1.jpg', ready: true },
        { path: 'mprof-hope/s/2.jpg', ready: true },
      ],
    }),
    // Where a person looks at every photo, nothing was found and nothing is said about it.
    item('mwait-06', 'meet_photo', 'macc-john', {
      priority: 4,
      dueAt: at(9 * HOUR + 30_000),
      labels: ['photo'],
      visibility: 'hidden',
      content: { kind: 'photo', position: 1, refusedAsUnder18: false },
      pictures: both('john'),
    }),
    item('mwait-07', 'meet_profile', 'macc-john', {
      priority: 5,
      dueAt: at(20 * HOUR),
      labels: ['contact', 'text'],
      visibility: 'hidden',
      content: {
        kind: 'profile',
        firstName: 'John',
        bio: 'Same name on the other app.',
        prompts: [],
      },
    }),
    item('mwait-08', 'meet_prompt', 'macc-hope', {
      priority: 5,
      dueAt: at(22 * HOUR),
      labels: ['solicitation', 'text'],
      visibility: 'hidden',
      content: { kind: 'prompt', key: 'simple_pleasure', answer: 'Being spoiled by a sponsor' },
    }),
    // Counts, not content: there is a person to look at and nothing to take down.
    item('mwait-09', 'meet_profile', 'macc-bayo', {
      priority: 5,
      dueAt: at(26 * HOUR),
      labels: ['contact', 'strikes'],
      visibility: 'shown',
      content: { kind: 'profile', firstName: 'Bayo', bio: 'Ask me about jollof.', prompts: [] },
    }),
    item('mwait-10', 'meet_profile', 'macc-dayo', {
      priority: 5,
      dueAt: at(27 * HOUR),
      labels: ['money_reports', 'risk', 'solicitation'],
      visibility: 'shown',
      content: { kind: 'profile', firstName: 'Dayo', prompts: [] },
    }),
    item('mwait-11', 'meet_game_answer', 'macc-aline', {
      priority: 5,
      dueAt: at(30 * HOUR),
      labels: ['hold', 'sexual'],
      visibility: 'hidden',
      country: 'RW',
      content: {
        kind: 'game_answer',
        gameKey: '',
        question: 'Truth: what would you never say on a first date?',
        answer: 'Ask me when we are alone',
        answeredAt: at(-18 * HOUR),
      },
    }),
    // Its owner deleted it while it waited.
    item('mwait-12', 'meet_status', 'macc-seun', {
      priority: 5,
      dueAt: at(31 * HOUR),
      labels: ['text', 'harassment'],
      visibility: 'gone',
    }),
  ];

  const bans: MockMeetBan[] = [
    {
      approvalId: 'mban-1',
      suspensionId: 'msus-4',
      accountId: 'macc-nelo',
      reason: 'ban_evasion',
      requestedBy: 'admin-elsewhere',
      requestedAt: at(-26 * HOUR),
      status: 'pending',
    },
    {
      approvalId: 'mban-2',
      suspensionId: 'msus-5',
      accountId: 'macc-yemi',
      reason: 'child_safety',
      requestedBy: 'admin-amina',
      requestedAt: at(-60 * DAY),
      status: 'approved',
    },
    {
      approvalId: 'mban-3',
      suspensionId: 'msus-7',
      accountId: 'macc-bola',
      reason: 'underage',
      requestedBy: 'admin-bisi',
      requestedAt: at(-35 * DAY),
      status: 'pending',
    },
  ];

  return {
    bans: Object.fromEntries(bans.map((b) => [b.approvalId, b])),
    people: Object.fromEntries(people.map((p) => [p.accountId, p])),
    reports: Object.fromEntries(reports.map((r) => [r.id, r])),
    waiting: Object.fromEntries(waiting.map((w) => [w.caseId, w])),
  };
}
