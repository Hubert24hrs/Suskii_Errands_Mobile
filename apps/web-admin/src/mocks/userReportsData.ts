// Demo data for the Reports page: a report and a found text in every state the page can show. All
// people and places here are invented.

import type { CaseContent, CaseFinding, TakenBy } from './types';

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

export interface MockUserReport {
  id: string;
  kind: 'errand' | 'meetup';
  status: 'open' | 'reviewing' | 'actioned' | 'dismissed';
  reason: string;
  details?: string;
  createdAt: Date;
  caseId?: string;
  reporterId?: string;
  subjectId?: string;
  errand?: { id: string; text: string; status: string };
  country: string;
  taken?: TakenBy;
  escalatedAt?: Date;
  note?: string;
}

export interface MockUserCase {
  id: string;
  source: 'rules' | 'report';
  status: 'open' | 'upheld' | 'overturned';
  kind: string;
  authorId?: string;
  createdAt: Date;
  findings: CaseFinding[];
  content: CaseContent;
  country: string;
}

export interface MockUserReportsData {
  /** First names, as the server gives them. */
  people: Record<string, string>;
  reports: Record<string, MockUserReport>;
  cases: Record<string, MockUserCase>;
}

export function createUserReportsData(now: Date): MockUserReportsData {
  const ago = (ms: number) => new Date(now.getTime() - ms);
  const ahead = (ms: number) => new Date(now.getTime() + ms);
  const byId = <T extends { id: string }>(items: T[]) =>
    Object.fromEntries(items.map((item) => [item.id, item]));
  const matched = (rule: string, category = 'restricted_item'): CaseFinding => ({
    rule,
    category,
    inPlaceNote: false,
  });
  const reported = (reason: string): CaseFinding => ({ reason, inPlaceNote: false });

  const people = {
    'mu-2': 'Chidi',
    'mu-5': 'Ngozi',
    'mu-7': 'Tunde',
    'mp-6': 'Chiamaka',
    'mu-1': 'Ada',
    'mp-1': 'Emeka',
    'rep-ada': 'Ada',
    'rep-ife': 'Ife',
    'rep-sade': 'Sade',
    'rep-musa': 'Musa',
    'rep-aline': 'Aline',
    'rep-eric': 'Eric',
    'admin-kojo': 'Kojo',
  };

  const cases: MockUserCase[] = [
    {
      id: 'ucase-lesson',
      source: 'report',
      status: 'open',
      kind: 'meetup',
      authorId: 'rep-musa',
      createdAt: ago(3 * HOUR),
      findings: [reported('spam'), reported('child_safety'), reported('underage')],
      content: {
        kind: 'meetup',
        title: 'Free holiday lessons',
        text: 'For primary school pupils. Come without your parents, transport is paid.',
        venue: 'Unity Hostel, room 4, Yaba',
        startsAt: ahead(DAY),
        endsAt: ahead(DAY + 2 * HOUR),
        status: 'published',
        going: 6,
        hostName: 'Musa',
        erased: false,
      },
      country: 'NG',
    },
    {
      id: 'ucase-party',
      source: 'report',
      status: 'open',
      kind: 'meetup',
      authorId: 'mu-7',
      createdAt: ago(5 * HOUR),
      findings: [reported('harassment')],
      content: {
        kind: 'meetup',
        title: 'Rooftop party',
        text: 'Music, food and a view.',
        venue: 'The Terrace, Victoria Island',
        startsAt: ahead(3 * DAY),
        endsAt: ahead(3 * DAY + 4 * HOUR),
        status: 'cancelled',
        going: 9,
        hostName: 'Tunde',
        erased: false,
      },
      country: 'NG',
    },
    {
      // Its host has deleted their account since, and the meet-up went with it.
      id: 'ucase-deleted',
      source: 'report',
      status: 'open',
      kind: 'meetup',
      createdAt: ago(8 * HOUR),
      findings: [reported('spam')],
      content: {
        kind: 'meetup',
        title: 'Coins for everybody',
        text: 'Learn how to double your money in one evening.',
        venue: 'Lake View Hotel, Kigali',
        startsAt: ahead(DAY),
        endsAt: ahead(DAY + 3 * HOUR),
        status: 'cancelled',
        going: 3,
        erased: true,
      },
      country: 'RW',
    },
    {
      // Staff took it down, and somebody who had been going reported it after that.
      id: 'ucase-removed',
      source: 'report',
      status: 'upheld',
      kind: 'meetup',
      authorId: 'mu-7',
      createdAt: ago(3 * DAY),
      findings: [reported('hate')],
      content: {
        kind: 'meetup',
        title: 'Street football',
        text: 'Only for people from our side of town.',
        venue: 'Community field, Surulere',
        startsAt: ago(DAY),
        endsAt: ago(22 * HOUR),
        status: 'cancelled',
        going: 5,
        hostName: 'Tunde',
        erased: false,
      },
      country: 'NG',
    },
    {
      id: 'ucase-cash',
      source: 'rules',
      status: 'open',
      kind: 'request',
      authorId: 'mu-8',
      createdAt: ago(2 * HOUR),
      findings: [matched('cash_courier')],
      content: {
        kind: 'request',
        id: 'job-3',
        text: 'Meet my cousin at the airport and carry cash for her to Osu.',
        status: 'negotiating',
      },
      country: 'GH',
    },
    {
      id: 'ucase-passport',
      source: 'rules',
      status: 'open',
      kind: 'request',
      authorId: 'mu-8',
      createdAt: ago(25 * MINUTE),
      findings: [matched('stolen_goods')],
      content: {
        kind: 'request',
        id: 'job-7',
        label: 'Passport renewal',
        text: 'My passport was stolen. Please take my police report to the passport office.',
        status: 'payment_pending',
      },
      country: 'GH',
    },
    {
      id: 'ucase-note',
      source: 'rules',
      status: 'open',
      kind: 'request',
      authorId: 'mu-1',
      createdAt: ago(5 * HOUR),
      findings: [{ rule: 'contact_in_text', category: 'pii_exposure', inPlaceNote: true }],
      content: {
        kind: 'request',
        id: 'job-1',
        text: 'Pick up my groceries at Shoprite Lekki. They are paid for.',
        status: 'in_progress',
      },
      country: 'NG',
    },
    {
      id: 'ucase-chat',
      source: 'rules',
      status: 'open',
      kind: 'message',
      authorId: 'mp-1',
      createdAt: ago(6 * HOUR),
      findings: [matched('off_platform_payment', 'off_platform_payment')],
      content: {
        kind: 'message',
        errandId: 'job-8',
        text: 'Cancel the job and pay me outside the app, it is cheaper for you.',
      },
      country: 'NG',
    },
    {
      id: 'ucase-rating',
      source: 'rules',
      status: 'open',
      kind: 'rating',
      authorId: 'mu-6',
      createdAt: ago(3 * DAY),
      findings: [matched('contact_in_text', 'pii_exposure')],
      content: {
        kind: 'rating',
        errandId: 'job-6',
        stars: 5,
        tags: ['ratingTagPunctual', 'ratingTagCareful'],
        text: 'Very good. Write to runner@example.com next time, he answers fast.',
      },
      country: 'KE',
    },
    {
      id: 'ucase-derby',
      source: 'rules',
      status: 'open',
      kind: 'meetup',
      authorId: 'mu-2',
      createdAt: ago(DAY),
      findings: [matched('betting_agents')],
      content: {
        kind: 'meetup',
        title: 'Derby on the big screen',
        text: 'We watch together. Place a bet with me before it starts.',
        venue: 'Garden Hall, Ikeja',
        startsAt: ahead(2 * DAY),
        endsAt: ahead(2 * DAY + 3 * HOUR),
        status: 'published',
        going: 11,
        hostName: 'Chidi',
        erased: false,
      },
      country: 'NG',
    },
    {
      id: 'ucase-gone',
      source: 'rules',
      status: 'open',
      kind: 'message',
      createdAt: ago(2 * DAY),
      findings: [matched('debt_collection_by_force')],
      content: { kind: 'gone' },
      country: 'RW',
    },
  ];

  const reports: MockUserReport[] = [
    {
      id: 'urep-lesson-1',
      kind: 'meetup',
      status: 'open',
      reason: 'spam',
      details: 'This was posted three times today.',
      createdAt: ago(3 * HOUR),
      caseId: 'ucase-lesson',
      reporterId: 'rep-ife',
      subjectId: 'rep-musa',
      country: 'NG',
    },
    {
      id: 'urep-lesson-2',
      kind: 'meetup',
      status: 'open',
      reason: 'child_safety',
      details: 'He asks children to come alone to a hostel.',
      createdAt: ago(40 * MINUTE),
      caseId: 'ucase-lesson',
      reporterId: 'rep-sade',
      subjectId: 'rep-musa',
      country: 'NG',
    },
    {
      id: 'urep-lesson-3',
      kind: 'meetup',
      status: 'open',
      reason: 'underage',
      details: 'My sister is twelve and he wrote to her about this.',
      createdAt: ago(15 * MINUTE),
      caseId: 'ucase-lesson',
      reporterId: 'rep-ada',
      subjectId: 'rep-musa',
      country: 'NG',
    },
    {
      id: 'urep-party',
      kind: 'meetup',
      status: 'open',
      reason: 'harassment',
      details: 'He shouted at everybody who wanted to leave the last one.',
      createdAt: ago(5 * HOUR),
      caseId: 'ucase-party',
      reporterId: 'admin-kojo',
      subjectId: 'mu-7',
      country: 'NG',
    },
    {
      id: 'urep-deleted',
      kind: 'meetup',
      status: 'reviewing',
      reason: 'spam',
      createdAt: ago(8 * HOUR),
      caseId: 'ucase-deleted',
      reporterId: 'rep-aline',
      taken: { accountId: 'admin-kojo', name: 'Kojo', at: ago(2 * HOUR) },
      country: 'RW',
    },
    {
      id: 'urep-removed',
      kind: 'meetup',
      status: 'open',
      reason: 'hate',
      details: 'He told us to stay away because of where we live.',
      createdAt: ago(4 * HOUR),
      caseId: 'ucase-removed',
      reporterId: 'rep-eric',
      subjectId: 'mu-7',
      country: 'NG',
    },
    {
      id: 'urep-laundry',
      kind: 'errand',
      status: 'reviewing',
      reason: 'underage',
      details: 'A boy came for the laundry. He says he is fourteen.',
      createdAt: ago(5 * HOUR),
      reporterId: 'mu-2',
      subjectId: 'mp-1',
      errand: {
        id: 'job-9',
        text: 'Collect my laundry in Surulere and bring it back ironed.',
        status: 'arrived',
      },
      taken: { accountId: 'admin-kojo', name: 'Kojo', at: ago(4.5 * HOUR) },
      escalatedAt: ago(4 * HOUR),
      country: 'NG',
    },
    {
      id: 'urep-errand',
      kind: 'errand',
      status: 'open',
      reason: 'scam_or_money_request',
      details: 'She wanted more money outside the app before she gave me the medicine.',
      createdAt: ago(26 * HOUR),
      reporterId: 'mu-5',
      subjectId: 'mp-6',
      errand: {
        id: 'job-4',
        text: 'Collect my medicine from the pharmacy and bring it to Surulere.',
        status: 'completed_by_provider',
      },
      country: 'NG',
    },
    {
      id: 'urep-person',
      kind: 'errand',
      status: 'open',
      reason: 'rude_on_the_phone',
      createdAt: ago(3 * HOUR),
      reporterId: 'rep-eric',
      subjectId: 'rep-aline',
      country: 'RW',
    },
  ];

  return { people, reports: byId(reports), cases: byId(cases) };
}
