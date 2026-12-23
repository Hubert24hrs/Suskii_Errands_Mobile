'use client';

// "Report or block" on an errand and in its chat, for the customer and for whoever does it (B15):
// what is wrong, more words if wanted, and a block. The errand itself goes on: no step, PIN or
// payment looks at blocks, only messages, offers and matching do. Mirrors
// apps/mobile/lib/features/shared/report_or_block.dart.

import { useRef, useState } from 'react';
import { useQuery, useQueryClient, type QueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { errorText } from '@/lib/errorText';
import { blockedWith, otherSideOf, wasGivenJob, type OtherSide } from '@/lib/jobPeople';
import { safetyRepository, userRepository } from '@/lib/repositories';
import {
  ERRAND_REPORT_REASONS,
  isTerminalJobStatus,
  type ErrandReportReason,
  type JobRequest,
} from '@/mocks/types';
import { ReportSheet, type Report } from './ReportSheet';

const quietButton =
  'self-start text-label-large text-ink-secondary underline-offset-4 hover:text-error hover:underline disabled:opacity-50 dark:text-ink-dark-secondary dark:hover:text-error-dark';

const FINISHED = ['confirmed', 'settlement_pending', 'settled'];

function isOver(job: JobRequest): boolean {
  return isTerminalJobStatus(job.status) || FINISHED.includes(job.status);
}

const blockKey = (id: string | undefined) => ['blocks', id];

/** Reads the blocks of `other` again, after a call that failed may have set or undone one. */
function readBlocksAgain(queryClient: QueryClient, other: OtherSide) {
  for (const id of blockedWith(other)) void queryClient.invalidateQueries({ queryKey: blockKey(id) });
}

/**
 * The other side of `job` for whoever is signed in, and whether they blocked them. Only their own
 * block: that somebody blocked them is not told, and shows as a refused message. `offersBlock` until
 * a worker is blocked as well as the business, which may have sent them after it was blocked.
 *
 * A worker a business sent can report the customer and not block them: the server closes a
 * conversation for a block between the customer and the provider who took the job, which is the
 * business.
 */
export function useOtherSide(job: JobRequest | undefined) {
  const me = useQuery({ queryKey: ['user', 'me'], queryFn: () => userRepository.getProfile() }).data?.id;
  const other = job && otherSideOf(job, me);
  const canBlock = other !== undefined && job !== undefined && !wasGivenJob(job, me);
  const hasBlocked = (id: string | undefined) => ({
    queryKey: blockKey(id),
    queryFn: () => safetyRepository.hasBlocked(id ?? ''),
    enabled: canBlock,
  });
  const account = useQuery(hasBlocked(other?.accountId));
  const person = useQuery(hasBlocked(other?.personId));
  const blocked = canBlock && account.data === true;
  // Not known yet counts as blocked, so that the switch does not come and go while the page opens.
  const nobodyLeft = blocked && (person.data ?? !person.isError);
  return { other, canBlock, blocked, offersBlock: canBlock && !nobodyLeft };
}

/** Under an errand or its chat: the way to report or block the other person, and once they are
 * blocked, that they are. Nothing while the errand has no other side. */
export function ReportOrBlock({
  job,
  dict,
  showBlocked = true,
  className = '',
}: {
  job: JobRequest;
  dict: Dictionary;
  /** Off where the page says so itself, in the chat. */
  showBlocked?: boolean;
  className?: string;
}) {
  const t = dict.report;
  const queryClient = useQueryClient();
  const { other, canBlock, blocked, offersBlock } = useOtherSide(job);
  const [open, setOpen] = useState(false);
  const [outcome, setOutcome] = useState<'reported' | 'blocked'>();
  // What staff have already, when the block after it failed: a retry only blocks.
  const reported = useRef<string | undefined>(undefined);

  if (!other) return null;

  const send = async ({ reason, details, block }: Report<ErrandReportReason>, idempotencyKey: string) => {
    const words = JSON.stringify([reason, details]);
    if (reported.current !== words) {
      await safetyRepository.reportUser({
        userId: other.personId,
        requestId: job.id,
        reason,
        details,
        idempotencyKey,
      });
      reported.current = words;
    }
    if (offersBlock && block) {
      try {
        for (const id of blockedWith(other)) await safetyRepository.blockUser(id, reason);
      } catch (error) {
        readBlocksAgain(queryClient, other);
        throw error;
      }
      for (const id of blockedWith(other)) queryClient.setQueryData(blockKey(id), true);
    }
    reported.current = undefined;
    return offersBlock && block;
  };

  const label = canBlock ? t.open : t.openReport;
  return (
    <section className={`flex flex-col gap-md ${className}`}>
      {showBlocked && blocked ? <BlockedNotice job={job} other={other} dict={dict} /> : null}
      {outcome === 'reported' || (outcome === 'blocked' && blocked) ? (
        <p role="status" data-testid="report-sent" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {outcome === 'blocked' ? t.sentBlocked : t.sent}
        </p>
      ) : null}
      <button
        type="button"
        data-testid="report-open"
        className={quietButton}
        onClick={() => {
          setOutcome(undefined);
          setOpen(true);
        }}
      >
        {label}
      </button>
      <ReportSheet
        dict={dict}
        open={open}
        onClose={() => setOpen(false)}
        title={label}
        reasons={ERRAND_REPORT_REASONS}
        words={t.errandReasons}
        blockLabel={offersBlock ? t.block : undefined}
        blockEffect={other.accountId === other.personId ? t.blockEffect : t.blockEffectBusiness}
        notes={isOver(job) ? [t.note] : [t.note, t.stillFinish]}
        send={send}
        onSent={(didBlock) => {
          setOpen(false);
          setOutcome(didBlock ? 'blocked' : 'reported');
        }}
      />
    </section>
  );
}

/** That the person blocked the other side, what they can still do, and the way back. In the chat it
 * stands where the message box was. */
export function BlockedNotice({ job, other, dict }: { job: JobRequest; other: OtherSide; dict: Dictionary }) {
  const t = dict.report;
  const queryClient = useQueryClient();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();

  const unblock = async () => {
    setBusy(true);
    setError(undefined);
    try {
      for (const id of blockedWith(other)) await safetyRepository.unblockUser(id);
      for (const id of blockedWith(other)) queryClient.setQueryData(blockKey(id), false);
    } catch (e) {
      setError(errorText(dict, e));
      readBlocksAgain(queryClient, other);
      setBusy(false);
    }
  };

  return (
    <div data-testid="report-blocked" className="flex flex-col gap-xs">
      <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{t.blockedByYou}</p>
      {isOver(job) ? null : (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.stillFinish}</p>
      )}
      {error ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
      <button
        type="button"
        data-testid="report-unblock"
        disabled={busy}
        onClick={() => void unblock()}
        className="self-start text-label-large text-brand-primary hover:underline disabled:opacity-50 dark:text-brand-secondary"
      >
        {t.unblock}
      </button>
    </div>
  );
}
