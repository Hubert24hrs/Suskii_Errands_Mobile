'use client';

// The number that finds somebody on the console's other pages, and the way to them in Meet safety.

import { useRouter } from 'next/navigation';
import { useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { hasMeet } from '@/lib/meetSuspensions';
import { isAppError } from '@/lib/repositories';
import { CopyButton } from '@/components/CopyButton';
import { adminRoles, can, useAdminSession } from '../_shared';
import { usePerson } from '../meet-safety/PersonNow';
import { sendToMeetSafety } from '../meet-safety/arrival';
import { Fact, plainButton } from '../meet-safety/parts';

export function Account({ accountId }: { accountId: string }) {
  const roles = adminRoles(useAdminSession().data);
  const words = dict.meetSafety.review.person;
  return (
    <div className="flex flex-col gap-md">
      <dl>
        <Fact name={words.accountId}>{accountId}</Fact>
      </dl>
      <div className="flex flex-wrap gap-sm">
        <CopyButton
          text={accountId}
          label={words.copyAccount}
          copiedLabel={dict.common.copied}
          className={plainButton}
        />
        {/* Asking about somebody is written to the audit log, so nobody asks who may not go there. */}
        {roles && can(roles, 'meetSafety.read') ? <OpenInMeet accountId={accountId} /> : null}
      </div>
    </div>
  );
}

function OpenInMeet({ accountId }: { accountId: string }) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const { data, error } = usePerson(accountId);
  // Not knowing is no reason to leave it out: the page it opens says what went wrong.
  const show = data ? hasMeet(data) : error && !isAppError(error, 'ERR_PROFILE_NOT_FOUND');
  if (!show) return null;
  return (
    <button
      type="button"
      className={plainButton}
      onClick={() => {
        sendToMeetSafety(queryClient, accountId);
        router.push('/meet-safety');
      }}
    >
      {dict.meetSafety.fromDirectory}
    </button>
  );
}
