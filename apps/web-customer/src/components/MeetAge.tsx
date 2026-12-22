'use client';

// The date of birth Suskii Meet asks for once, before somebody hosts or joins a meet-up. It opens
// over the page that needs it, which keeps what was typed, and that page then goes on. Somebody it
// turned away reads why where the meet-ups would be: the server closes the list to them, and every
// meet-up of somebody else (20261222130000).

import { useEffect, useId, useRef, useState, type ReactNode } from 'react';
import Link from 'next/link';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { errorText } from '@/lib/errorText';
import { newIdempotencyKey } from '@/lib/idempotency';
import { afterMeetAge, ageOn, asksMeetAge } from '@/lib/meetAge';
import { ErrorCodes, isAppError, meetAccessRepository } from '@/lib/repositories';
import { Modal } from './Modal';
import { StateBlock } from './StateBlock';

const stateQuery = {
  queryKey: ['meetV5', 'state'],
  queryFn: () => meetAccessRepository.getState(),
  retry: false,
};

const button =
  'min-h-12 rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const text = 'text-body-large text-ink-primary dark:text-ink-dark-primary';
const small = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const card =
  'flex flex-col items-start gap-md rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';
const cardTitle = 'text-title-large text-ink-primary dark:text-ink-dark-primary';
const link = 'text-brand-primary underline underline-offset-2 dark:text-brand-secondary';

export function useMeetAge(
  locale: Locale,
  dict: Dictionary,
): {
  after: <T>(action: () => Promise<T>) => Promise<T | undefined>;
  dialog: ReactNode;
  /** What stands in place of meet-ups the server would not show for their age, else undefined. */
  refusal: (error: unknown) => ReactNode | undefined;
} {
  const state = useQuery(stateQuery);
  const [asked, setAsked] = useState<{ done: (given: boolean) => void }>();
  const ask = () => new Promise<boolean>((done) => setAsked({ done }));
  const eligibility = state.data?.eligibility;
  return {
    after: (action) => afterMeetAge(state.data, ask, action),
    refusal: (error) => {
      const closed =
        isAppError(error, ErrorCodes.meetUnavailable) ||
        (eligibility === 'refused' && isAppError(error, ErrorCodes.meetupNotFound));
      if (!closed) return undefined;
      if (state.isPending) return <StateBlock variant="loading" />;
      // They may try once more after thirty days, and nothing opens until they do.
      if (state.data?.v5 && eligibility === 'none') {
        return (
          <section className={card} data-testid="meet-age-again">
            <h2 className={cardTitle}>{dict.meetV5.ageTitle}</h2>
            <p className={text}>{dict.meetV5.ageBody}</p>
            <button type="button" className={button} onClick={() => void ask()}>
              {dict.meetV5.ageContinue}
            </button>
          </section>
        );
      }
      const refused = eligibility === 'refused';
      return (
        <section className={card} data-testid="meet-turned-away">
          <h2 className={cardTitle}>{refused ? dict.meetV5.notYetTitle : dict.meetV5.unavailableTitle}</h2>
          {refused ? <p className={text}>{dict.meetV5.notYetBody}</p> : null}
          <Link href={`/${locale}/support`} className={`py-sm text-body-medium ${link}`}>
            {refused ? dict.meetV5.notYetSupport : dict.meetV5.unavailableSupport}
          </Link>
        </section>
      );
    },
    // Beside a form, never in it: a form cannot hold another one.
    dialog: asked ? (
      <MeetAgeDialog
        locale={locale}
        dict={dict}
        onDone={(given) => {
          setAsked(undefined);
          asked.done(given);
        }}
      />
    ) : null,
  };
}

function MeetAgeDialog({
  locale,
  dict,
  onDone,
}: {
  locale: Locale;
  dict: Dictionary;
  onDone: (given: boolean) => void;
}) {
  const t = dict.meetV5;
  const dateId = useId();
  const queryClient = useQueryClient();
  // Read again: the server may know more than what the page was opened with.
  const state = useQuery({ ...stateQuery, refetchOnMount: 'always' });
  const [date, setDate] = useState('');
  const intent = useRef<{ of: string; key: string }>(undefined);

  const checkIn = useMutation({
    mutationFn: async (version: number) => {
      const of = `${date}|${version}`;
      if (intent.current?.of !== of) intent.current = { of, key: newIdempotencyKey() };
      try {
        return await meetAccessRepository.checkIn(date, version, intent.current.key);
      } catch (error) {
        // Given on the phone, or in another tab, since: that date stays, and they may go on.
        if (isAppError(error, ErrorCodes.meetAgeAlreadySet)) return 'eligible';
        throw error;
      }
    },
    onSuccess: (answer) => {
      // Which meet-ups somebody is shown changes with it too.
      for (const read of ['meetV5', 'meetups']) void queryClient.invalidateQueries({ queryKey: [read] });
      if (answer === 'eligible') onDone(true);
    },
    onError: (error) => {
      if (isAppError(error, ErrorCodes.meetGuidelinesOutdated)) void state.refetch();
    },
  });

  const asks = asksMeetAge(state.data);
  const notAsked = state.data !== undefined && !asks && !state.isFetching && !state.isError;
  useEffect(() => {
    if (notAsked) onDone(true);
  }, [notAsked, onDone]);

  const back = () => onDone(false);
  const answer = checkIn.data ?? (asks ? state.data?.eligibility : undefined);
  if (answer === 'refused' || answer === 'unavailable') {
    const refused = answer === 'refused';
    return (
      // A key of its own, so that the dialog takes the focus again and its new name is read out.
      <Modal
        key={answer}
        open
        onClose={back}
        title={refused ? t.notYetTitle : t.unavailableTitle}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg" data-testid="meet-age-refused">
          {refused ? <p className={text}>{t.notYetBody}</p> : null}
          <button type="button" className={button} onClick={back} data-testid="meet-age-back">
            {t.notYetBack}
          </button>
          <Link href={`/${locale}/support`} className={`self-center py-sm text-body-medium ${link}`}>
            {refused ? t.notYetSupport : t.unavailableSupport}
          </Link>
        </div>
      </Modal>
    );
  }

  const today = new Date();
  const age = date === '' ? undefined : ageOn(date, today);
  // A year still being typed is two thousand years ago. The server takes no age over 99 either.
  const real = age !== undefined && age >= 0 && age <= 99;
  const guidelines = state.data?.guidelines;
  const ready = real && guidelines !== undefined && !checkIn.isPending;
  return (
    <Modal open onClose={back} title={t.ageTitle} closeLabel={dict.common.close}>
      {!asks ? (
        state.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, state.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void state.refetch()}
          />
        ) : (
          <StateBlock variant="loading" />
        )
      ) : (
        <form
          className="flex flex-col gap-lg"
          data-testid="meet-age"
          onSubmit={(e) => {
            e.preventDefault();
            if (ready) checkIn.mutate(guidelines.requiredVersion);
          }}
        >
          <p className={text}>{t.ageBody}</p>
          <div className="flex flex-col gap-xs">
            <label htmlFor={dateId} className="text-label-large text-ink-primary dark:text-ink-dark-primary">
              {t.ageLabel}
            </label>
            <input
              id={dateId}
              type="date"
              autoComplete="bday"
              value={date}
              max={`${today.getFullYear()}-12-31`}
              disabled={checkIn.isPending}
              onChange={(e) => setDate(e.target.value)}
              data-testid="meet-age-date"
              className="min-h-12 w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
            />
            {/* So that a wrong year is noticed before it is sent. */}
            <p aria-live="polite" className={`min-h-5 ${small}`} data-testid="meet-age-is">
              {real ? t.ageIs.replace('{age}', String(age)) : ''}
            </p>
          </div>
          {checkIn.error ? (
            <p role="alert" className="text-body-medium text-error dark:text-error-dark">
              {errorText(dict, checkIn.error)}
            </p>
          ) : null}
          <button type="submit" className={button} disabled={!ready} data-testid="meet-age-continue">
            {t.ageContinue}
          </button>
          <p className={small}>
            {t.ageTermsPrefix}{' '}
            {guidelines?.url ? (
              <a href={guidelines.url} target="_blank" rel="noopener noreferrer" className={link}>
                {t.ageTermsLink}
              </a>
            ) : (
              t.ageTermsLink
            )}
            .
          </p>
        </form>
      )}
    </Modal>
  );
}
