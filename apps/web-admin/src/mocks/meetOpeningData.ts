// Demo data for the opening checklist and the testers of Meet: a line in every state the page can
// show. The lines are the server's own (admin_meet_readiness); the people are invented.

import type { MeetChecklistItem, MeetTester } from './types';

export interface MockChecklistItem extends Omit<MeetChecklistItem, 'done' | 'changedByName'> {
  /** What somebody ticked, or what the server found for a line of its own. */
  ticked: boolean;
  /** A page counts only when it is ticked and published in every country Meet opens in. */
  published?: boolean;
}

export interface MockMeetOpeningData {
  checklist: Record<string, MockChecklistItem>;
  testers: Record<string, MeetTester>;
}

const DAY = 86_400_000;

export function createMeetOpeningData(now: Date): MockMeetOpeningData {
  const ago = (days: number) => new Date(now.getTime() - days * DAY);
  const line = (
    id: string,
    gates: string[],
    more: Partial<MockChecklistItem> = {},
  ): MockChecklistItem => ({ id, gates, auto: false, ticked: false, ...more });
  const ticked = (days: number, note: string, changedBy = 'admin-amina') => ({
    ticked: true,
    changedBy,
    changedAt: ago(days),
    note,
  });

  // In the order the server sends them: by milestone, then by name.
  const checklist = [
    line('backups_running', ['m1', 'm2', 'vip'], ticked(2, 'Three daily copies seen on the backups page.')),
    line('childsafety_contact_live', ['m1'], ticked(1, 'A test message arrived in the shared inbox.')),
    line('counsel_od37_od38_od42', ['m1'], ticked(6, 'All three have an answer in the decisions list.', 'admin-elsewhere')),
    line('csae_page_live', ['m1'], { ...ticked(1, 'Opened it on a phone, it loads.'), published: false }),
    line('meet_auto_holds_configured', ['m1'], { auto: true, ticked: true }),
    line('meet_child_safety_responder', ['m1'], { auto: true, ticked: true }),
    line('meet_guidelines_page_live', ['m1'], { published: true }),
    line('meet_moderators_staffed', ['m1'], { auto: true, ticked: true }),
    line('owner_od39_od40_od41', ['m1'], { ticked: true }),
    line('play_child_safety_standards', ['m1']),
    line('play_content_rating', ['m1'], ticked(3, 'Answered again, now with purchases.')),
    line('play_data_safety', ['m1'], ticked(3, 'Photos and messages are on the form.')),
    line('play_listing_meet_copy', ['m1'], {
      changedBy: 'admin-amina',
      changedAt: ago(1),
      note: 'The new text is not on the store page yet.',
    }),
    line('play_restrict_minor_access', ['m1'], ticked(1, 'Switched on and saved.')),
    line('supabase_plan_upgraded', ['m1', 'm2', 'vip'], ticked(4, 'The billing page says Pro.')),
    line('billing_secret_set', ['m2_testers', 'm2']),
    line('payments_profile_ok', ['m2_testers', 'm2', 'vip_testers', 'vip']),
    line('products_created', ['m2_testers', 'm2', 'vip_testers', 'vip'], ticked(2, 'Seven plans and three boosts.')),
    line('rtdn_test_received', ['m2_testers', 'm2'], { auto: true }),
    line('counsel_cowrie_terms', ['m2']),
    line('license_tests_passed', ['m2', 'vip']),
    line('merchant_bank_tax_done', ['m2', 'vip']),
    line('owner_od51_revenue', ['m2', 'vip']),
    line('revenuecat_configured', ['vip_testers', 'vip'], ticked(2, 'Project, webhook and keys are in place.')),
    line('revenuecat_webhook_received', ['vip_testers', 'vip'], { auto: true }),
  ];

  const testers: MeetTester[] = [
    {
      accountId: 'mu-1',
      name: 'Ada Okafor',
      country: 'NG',
      note: 'Checks photos on a small phone.',
      addedBy: 'admin-amina',
      addedAt: ago(8),
    },
    { accountId: 'mu-9', country: 'RW', addedBy: 'admin-elsewhere', addedAt: ago(5) },
  ];

  return {
    checklist: Object.fromEntries(checklist.map((item) => [item.id, item])),
    testers: Object.fromEntries(testers.map((tester) => [tester.accountId, tester])),
  };
}
