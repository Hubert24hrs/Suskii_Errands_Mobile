'use client';

// One meet-up: what, when, where, who is going (for the host and the people
// going only), the action that fits (join, leave or cancel), and for everybody
// but its host a way to report it and to block the host.

import { useState } from 'react';
import Link from 'next/link';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { retryMeetup } from '@/lib/meetAge';
import { ErrorCodes, isAppError, meetupRepository } from '@/lib/repositories';
import { MEETUP_REPORT_REASONS } from '@/mocks/types';
import { useMeetAge } from '@/components/MeetAge';
import { ReportSheet } from '@/components/ReportSheet';
import { StateBlock } from '@/components/StateBlock';
import { errorText } from '../../../requests/_shared';
import { card, fill, isOver, meetupWhen, primaryButton, secondaryButton, spotsLeft } from '../../_shared';

const quietButton =
  'text-label-large text-ink-secondary underline-offset-4 hover:text-error hover:underline dark:text-ink-dark-secondary dark:hover:text-error-dark';

export function MeetDetailClient({
  locale,
  dict,
  meetupId,
}: {
  locale: Locale;
  dict: Dictionary;
  meetupId: string;
}) {
  const queryClient = useQueryClient();
  // One key per intent, so a retry after a lost response is the same join
  // or cancel on the server.
  const [joinKey, setJoinKey] = useState(() => newIdempotencyKey());
  const [cancelKey] = useState(() => newIdempotencyKey());
  const [confirming, setConfirming] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [sheet, setSheet] = useState<'report' | 'block'>();
  const [outcome, setOutcome] = useState<'reported' | 'blocked'>();

  const meetup = useQuery({
    queryKey: ['meetups', 'one', meetupId],
    queryFn: () => meetupRepository.getMeetup(meetupId),
    // Blocking its host takes it away from whoever is looking at it.
    enabled: outcome !== 'blocked',
    retry: retryMeetup,
  });
  // One that was here and is no longer: what is still on the page would be an invitation to join it.
  const gone = isAppError(meetup.error, ErrorCodes.meetupNotFound);
  const m = meetup.data;
  const canSee = !!m && m.status !== 'cancelled' && (m.isHost || m.isAttending);
  const attendees = useQuery({
    queryKey: ['meetups', 'attendees', meetupId, canSee],
    queryFn: () => meetupRepository.attendees(meetupId),
    enabled: canSee,
  });

  const age = useMeetAge(locale, dict);
  const refusal = age.refusal(meetup.error);
  const refresh = () => void queryClient.invalidateQueries({ queryKey: ['meetups'] });
  const onError = (e: unknown) => setError(errorText(dict, e));

  const join = useMutation({
    mutationFn: () => age.after(() => meetupRepository.joinMeetup(meetupId, joinKey)),
    onSuccess: (going) => {
      if (going === undefined) return;
      setJoinKey(newIdempotencyKey());
      setError(null);
      refresh();
    },
    onError,
  });
  const leave = useMutation({
    mutationFn: () => meetupRepository.leaveMeetup(meetupId),
    onSuccess: refresh,
    onError,
  });
  const cancel = useMutation({
    mutationFn: () => meetupRepository.cancelMeetup(meetupId, cancelKey),
    onSuccess: () => {
      setConfirming(false);
      refresh();
    },
    onError,
  });
  const busy = join.isPending || leave.isPending || cancel.isPending;

  const sent = (blocked: boolean) => {
    setSheet(undefined);
    setOutcome(blocked ? 'blocked' : 'reported');
    if (!blocked) return;
    // The host's meet-ups are gone from every list, and the pages of them read before are not kept.
    for (const read of ['one', 'attendees']) queryClient.removeQueries({ queryKey: ['meetups', read] });
    for (const list of ['list', 'mine']) void queryClient.invalidateQueries({ queryKey: ['meetups', list] });
  };
  const sheetProps = {
    dict,
    onClose: () => setSheet(undefined),
    reasons: MEETUP_REPORT_REASONS,
    words: { fake_or_impersonation: dict.meet.reportFake },
    notes: [dict.meet.reportNote],
    send: (report: Parameters<typeof meetupRepository.reportMeetup>[1], key: string) =>
      meetupRepository.reportMeetup(meetupId, report, key),
    onSent: sent,
  };

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <Link href={`/${locale}/meet/events`} className="text-label-large text-brand-primary hover:underline">
        ← {dict.meet.back}
      </Link>
      <div className="mt-lg">
        {outcome === 'blocked' ? (
          <p
            role="status"
            data-testid="meet-blocked"
            className={`${card} text-body-large text-ink-primary dark:text-ink-dark-primary`}
          >
            {dict.meet.reportSentBlocked}
          </p>
        ) : meetup.isPending ? (
          <StateBlock variant="loading" />
        ) : refusal ? (
          refusal
        ) : meetup.isLoadingError || gone ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, meetup.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void meetup.refetch()}
          />
        ) : (
          (() => {
            const now = Date.now();
            const mm = meetup.data;
            const cancelled = mm.status === 'cancelled';
            const over = isOver(mm);
            const full = mm.attendeeCount >= mm.capacity;
            const canJoin =
              !mm.isHost && !mm.isAttending && !cancelled && !full && Date.parse(mm.startsAt) > now;
            return (
              <article className={`${card} flex flex-col gap-md`}>
                <p className="text-label-small uppercase tracking-wide text-brand-primary dark:text-brand-secondary">
                  {dict.meet.topics[mm.topic]}
                </p>
                <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{mm.title}</h1>
                {/* One our team took down comes without its host's name. */}
                {mm.hostFirstName ? (
                  <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                    {fill(dict.meet.hostedBy, { name: mm.hostFirstName })}
                  </p>
                ) : null}
                {cancelled ? (
                  <div data-testid="meet-cancelled">
                    <p className="text-title-medium text-error dark:text-error-dark">{dict.meet.cancelled}</p>
                    <p className="mt-xs text-body-large text-ink-primary dark:text-ink-dark-primary">
                      {dict.meet.cancelledBody}
                    </p>
                  </div>
                ) : over ? (
                  <p className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{dict.meet.finished}</p>
                ) : null}
                <dl className="grid gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                  <div>🕒 {meetupWhen(mm.startsAt)}</div>
                  <div>📍 {mm.venueName}</div>
                  {cancelled ? null : (
                    <div>
                      👥 {fill(dict.meet.going, { count: mm.attendeeCount })}
                      {over
                        ? ''
                        : ` · ${full ? dict.meet.full : fill(dict.meet.spotsLeft, { count: spotsLeft(mm) })}`}
                    </div>
                  )}
                </dl>
                {mm.description ? (
                  <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{mm.description}</p>
                ) : null}
                {error ? (
                  <p role="alert" className="text-body-medium text-error dark:text-error-dark">
                    {error}
                  </p>
                ) : null}
                <div className="flex flex-wrap gap-md">
                  {canJoin ? (
                    <button
                      type="button"
                      className={primaryButton}
                      disabled={busy}
                      onClick={() => join.mutate()}
                      data-testid="meet-join"
                    >
                      {dict.meet.join}
                    </button>
                  ) : mm.isAttending && !cancelled && !over ? (
                    <button
                      type="button"
                      className={secondaryButton}
                      disabled={busy}
                      onClick={() => leave.mutate()}
                      data-testid="meet-leave"
                    >
                      {dict.meet.leave}
                    </button>
                  ) : mm.isHost && !cancelled && !over ? (
                    confirming ? (
                      <div className="flex flex-col gap-sm">
                        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
                          {dict.meet.cancelConfirm}
                        </p>
                        <div className="flex gap-md">
                          <button
                            type="button"
                            className={primaryButton}
                            disabled={busy}
                            onClick={() => cancel.mutate()}
                            data-testid="meet-cancel-confirm"
                          >
                            {dict.meet.cancel}
                          </button>
                          <button type="button" className={secondaryButton} onClick={() => setConfirming(false)}>
                            {dict.common.back}
                          </button>
                        </div>
                      </div>
                    ) : (
                      <button
                        type="button"
                        className={secondaryButton}
                        onClick={() => setConfirming(true)}
                        data-testid="meet-cancel"
                      >
                        {dict.meet.cancel}
                      </button>
                    )
                  ) : null}
                </div>
                {/* No names at all is what somebody gets whom Meet turned away since. */}
                {canSee && attendees.data?.length ? (
                  <section className="mt-md">
                    <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
                      {dict.meet.attendees}
                    </h2>
                    <ul className="mt-sm flex flex-wrap gap-sm">
                      {attendees.data.map((a, i) => (
                        <li
                          key={`${a.firstName}-${i}`}
                          className="rounded-pill border border-outline px-md py-xs text-label-large text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary"
                        >
                          {a.isHost ? '★ ' : ''}
                          {a.firstName}
                        </li>
                      ))}
                    </ul>
                  </section>
                ) : null}
                <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{dict.meet.safetyBody}</p>
                {mm.isHost ? null : (
                  <>
                    <div className="flex flex-wrap gap-lg border-t border-outline pt-md dark:border-outline-dark">
                      <button
                        type="button"
                        className={quietButton}
                        onClick={() => setSheet('report')}
                        data-testid="meet-report"
                      >
                        {dict.meet.report}
                      </button>
                      <button
                        type="button"
                        className={quietButton}
                        onClick={() => setSheet('block')}
                        data-testid="meet-block"
                      >
                        {dict.meet.block}
                      </button>
                    </div>
                    {outcome === 'reported' ? (
                      <p
                        role="status"
                        data-testid="meet-reported"
                        className="text-body-medium text-ink-primary dark:text-ink-dark-primary"
                      >
                        {dict.report.sent}
                      </p>
                    ) : null}
                    <ReportSheet
                      {...sheetProps}
                      open={sheet === 'report'}
                      title={dict.meet.report}
                      about={mm.title}
                      blockLabel={dict.meet.reportBlock}
                      blockEffect={dict.meet.blockNote}
                    />
                    <ReportSheet
                      {...sheetProps}
                      open={sheet === 'block'}
                      title={dict.meet.block}
                      body={dict.meet.blockBody}
                      sendLabel={dict.meet.blockSend}
                    />
                  </>
                )}
              </article>
            );
          })()
        )}
      </div>
      {age.dialog}
    </div>
  );
}
