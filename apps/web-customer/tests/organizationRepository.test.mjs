// A business's team on Supabase (C16 and D6, 2026-12-22): people are invited by email address,
// because an invitation by phone was matched to a number nobody signs in with and never arrived.
// Run: npm test -w apps/web-customer
import assert from 'node:assert/strict';
import { test } from 'node:test';

import './support/site.mjs';

const { SupabaseOrganizationRepository } = await import('../src/lib/supabase/organizationRepository.ts');

const ORGANIZATION = {
  id: 'org-1',
  name: 'SwiftErrands Ltd',
  owner_id: 'user-1',
  verification_status: 'verified',
  payout_account_set: true,
  member_count: 2,
  active_vehicle_count: 0,
  my_role: 'owner',
};

const MEMBERS = [
  { user_id: 'user-1', display_name: 'Ada', role: 'owner', status: 'active', verification_status: 'verified' },
  { user_id: 'inv-1', display_name: 'c***@e***.com', role: 'worker', status: 'invited', verification_status: 'pending' },
];

function repository(organization = ORGANIZATION) {
  const asked = [];
  const answers = { my_organization: [organization], my_organization_members: MEMBERS, invite_member_by_email: 'inv-1' };
  const rpc = async (name, args) => {
    asked.push([name, args]);
    return answers[name];
  };
  return { asked, organizations: new SupabaseOrganizationRepository({ rpc }) };
}

test('an invitation goes to an email address', async () => {
  const { asked, organizations } = repository();
  await organizations.inviteMember({ email: 'chidi@example.com', role: 'worker', idempotencyKey: 'key-1' });
  assert.deepEqual(asked.at(-1), [
    'invite_member_by_email',
    { p_idempotency_key: 'key-1', p_organization_id: 'org-1', p_email: 'chidi@example.com', p_role: 'worker' },
  ]);
});

test('somebody who has not accepted yet is an invitation, not a member', async () => {
  const members = await repository().organizations.getMembers();
  assert.deepEqual(
    members.map((m) => [m.displayName, m.invited]),
    [
      ['Ada', false],
      ['c***@e***.com', true],
    ],
  );
});

test("the page knows the person's own role, which decides what it offers them", async () => {
  assert.equal((await repository().organizations.getMyOrganization()).myRole, 'owner');
  const { organizations } = repository({ ...ORGANIZATION, my_role: 'worker' });
  assert.equal((await organizations.getMyOrganization()).myRole, 'worker');
});
