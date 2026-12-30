'use client';

// /meet/account (design §7.1): the Meet account controls the website keeps —
// a read-only summary of your profile, visibility, pause, privacy, the
// blocked list and deleting the Meet profile. Building the profile, photos,
// reports and blocks happen in the app, where the content is (OD-39).

import { useState, type ReactNode } from 'react';
import Link from 'next/link';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  ErrorCodes,
  isAppError,
  meetAccessRepository,
  meetProfileRepository,
  meetSafetyRepository,
} from '@/lib/repositories';
import type { MeetPrivacy, MeetProfileStatus } from '@/mocks/types';
import { MeetPlanNote } from '@/components/MeetPlanNote';
import { StateBlock } from '@/components/StateBlock';
import { errorText } from '../../requests/_shared';
import { card, fill, primaryButton, secondaryButton } from '../_shared';

/** One idempotency key per intent, kept until that intent succeeds. */
function useIntentKeys() {
  const [keys] = useState(() => new Map<string, string>());
  return {
    key: (intent: string) => {
      let k = keys.get(intent);
      if (!k) {
        k = newIdempotencyKey();
        keys.set(intent, k);
      }
      return k;
    },
    done: (intent: string) => keys.delete(intent),
  };
}

function Toggle({
  id,
  label,
  note,
  checked,
  disabled,
  onChange,
}: {
  id: string;
  label: string;
  note?: string;
  checked: boolean;
  disabled?: boolean;
  onChange: (value: boolean) => void;
}) {
  return (
    <label
      htmlFor={id}
      className="flex items-center justify-between gap-md text-body-large text-ink-primary dark:text-ink-dark-primary"
    >
      <span>
        {label}
        {note ? (
          <span className="block text-body-small text-ink-secondary dark:text-ink-dark-secondary">{note}</span>
        ) : null}
      </span>
      <input
        id={id}
        data-testid={id}
        type="checkbox"
        role="switch"
        checked={checked}
        disabled={disabled}
        onChange={(e) => onChange(e.target.checked)}
        className="h-5 w-5 accent-brand-primary"
      />
    </label>
  );
}

export function MeetAccountClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.meetV5;
  const queryClient = useQueryClient();
  const intents = useIntentKeys();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirmingDelete, setConfirmingDelete] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  const state = useQuery({
    queryKey: ['meetV5', 'state'],
    queryFn: () => meetAccessRepository.getState(),
    retry: false,
  });
  const v5 = state.data?.v5 === true;
  // The server refuses this to somebody suspended, not yet on the changed guidelines, or whose
  // account cannot use Meet. All of them may still delete their profile, so the answer is why.
  const me = useQuery({
    queryKey: ['meetV5', 'me'],
    queryFn: () =>
      meetProfileRepository.getMyProfile().catch((error: unknown) => {
        if (isAppError(error, ErrorCodes.meetSuspended)) return 'suspended' as const;
        if (isAppError(error, ErrorCodes.meetGuidelinesOutdated)) return 'outdated' as const;
        if (isAppError(error, ErrorCodes.meetUnavailable)) return 'unavailable' as const;
        throw error;
      }),
    enabled: v5,
  });
  // The last of them is refused the blocked list too: left out, or it would say nobody is blocked.
  const blocksClosed = me.data === 'unavailable';
  const blocked = useQuery({
    queryKey: ['meetV5', 'blocked'],
    queryFn: () => meetSafetyRepository.blockedProfiles(),
    enabled: v5,
  });

  async function run(intent: string, action: (key: string) => Promise<unknown>) {
    setBusy(true);
    setError(null);
    try {
      await action(intents.key(intent));
      intents.done(intent);
      await queryClient.invalidateQueries({ queryKey: ['meetV5'] });
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  }

  const statusLabel = (status: MeetProfileStatus): string =>
    status === 'active' ? t.statusActive : status === 'pending_review' ? t.statusPending : t.statusDraft;

  let body: ReactNode;
  if (state.isPending || (v5 && me.isPending)) {
    body = <StateBlock variant="loading" />;
  } else if (state.isLoadingError || (v5 && me.isLoadingError)) {
    body = (
      <StateBlock
        variant="error"
        errorMessage={errorText(dict, me.error ?? state.error)}
        retryLabel={dict.common.retry}
        // The blocked list too: it is asked for at the same time, and has failed with the rest.
        onRetry={() => void queryClient.invalidateQueries({ queryKey: ['meetV5'] })}
      />
    );
  } else if (!v5) {
    body = (
      <div className={card} data-testid="meet-account-off">
        <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{t.notOn}</p>
        <Link href={`/${locale}/meet/events`} className={`mt-lg inline-block ${secondaryButton}`}>
          {t.eventsCta}
        </Link>
      </div>
    );
  } else {
    const refused = typeof me.data === 'string' ? me.data : undefined;
    const mine = typeof me.data === 'string' ? undefined : me.data;
    const profile = mine?.profile;
    const privacy = mine?.privacy;
    const canDelete = refused ? state.data?.profile !== undefined : profile !== undefined;
    const setPrivacy = (patch: Partial<MeetPrivacy>) => {
      if (!privacy) return;
      const next = { ...privacy, ...patch };
      // A setting's intent names the value it sets: the server hashes the
      // arguments with the key, so one key for both values would refuse the
      // way back (ERR_IDEMPOTENCY_KEY_REUSED) after a lost answer.
      const intent = `meet.privacy:${next.hideFromErrandContacts}:${next.showGender}:${next.readReceipts}`;
      void run(intent, (key) => meetProfileRepository.setPrivacy(next, key));
    };
    body = (
      <div className="flex flex-col gap-xl">
        {notice ? (
          <p role="status" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {notice}
          </p>
        ) : null}
        {refused ? (
          <div className={`${card} flex flex-col gap-sm`} data-testid="meet-account-refused">
            <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">
              {refused === 'suspended'
                ? t.suspended
                : refused === 'outdated'
                  ? t.guidelinesChanged
                  : dict.errors.ERR_MEET_UNAVAILABLE}
            </p>
            {canDelete && !blocksClosed ? (
              <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.stillHere}</p>
            ) : null}
          </div>
        ) : profile ? (
          <section className={card} data-testid="meet-account-profile">
            <p className="text-title-large text-ink-primary dark:text-ink-dark-primary">
              {fill(t.summary, { name: profile.firstName ?? '', photos: mine?.approvedPhotos ?? 0 })}
            </p>
            <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              {/* As `meet_get_state` tells it: a sign-up that was left is not "in review". */}
              {statusLabel(state.data?.profile?.status ?? profile.status)}
            </p>
            <div className="mt-lg flex flex-col gap-lg">
              <Toggle
                id="meet-visible"
                label={t.visible}
                checked={profile.discoverable}
                disabled={busy}
                onChange={(v) =>
                  void run(`meet.discoverable:${v}`, (key) => meetProfileRepository.setDiscoverable(v, key))
                }
              />
              <Toggle
                id="meet-paused"
                label={t.paused}
                note={t.pausedNote}
                checked={profile.paused}
                disabled={busy}
                onChange={(v) => void run(`meet.pause:${v}`, (key) => meetProfileRepository.setPaused(v, key))}
              />
            </div>
          </section>
        ) : (
          <p className={card} data-testid="meet-account-noprofile">
            {t.noProfile}
          </p>
        )}

        {privacy && profile ? (
          <section className={card}>
            <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.privacyTitle}</h2>
            <div className="mt-lg flex flex-col gap-lg">
              <Toggle
                id="meet-hide-errands"
                label={t.hideFromErrandContacts}
                checked={privacy.hideFromErrandContacts}
                disabled={busy}
                onChange={(v) => setPrivacy({ hideFromErrandContacts: v })}
              />
              <Toggle
                id="meet-show-gender"
                label={t.showGender}
                checked={privacy.showGender}
                disabled={busy}
                onChange={(v) => setPrivacy({ showGender: v })}
              />
              <Toggle
                id="meet-read-receipts"
                label={t.readReceipts}
                checked={privacy.readReceipts}
                disabled={busy}
                onChange={(v) => setPrivacy({ readReceipts: v })}
              />
            </div>
          </section>
        ) : null}

        {blocksClosed ? null : (
          <section className={card}>
            <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.blockedTitle}</h2>
            <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.unblockNote}</p>
            {blocked.isPending ? (
              <StateBlock variant="loading" />
            ) : blocked.isLoadingError ? (
              <StateBlock
                variant="error"
                errorMessage={errorText(dict, blocked.error)}
                retryLabel={dict.common.retry}
                onRetry={() => void blocked.refetch()}
              />
            ) : blocked.data.length === 0 ? (
              <p className="mt-lg text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.blockedEmpty}</p>
            ) : (
              <ul className="mt-lg flex flex-col gap-md">
                {blocked.data.map((b) => (
                  <li key={b.profileId} className="flex items-center justify-between gap-md">
                    <span className="text-body-large text-ink-primary dark:text-ink-dark-primary">
                      {b.firstName ?? t.someone}
                    </span>
                    <button
                      type="button"
                      className={secondaryButton}
                      disabled={busy}
                      data-testid={`meet-unblock-${b.profileId}`}
                      onClick={() =>
                        void run(`meet.unblock:${b.profileId}`, (key) => meetSafetyRepository.unblock(b.profileId, key))
                      }
                    >
                      {t.unblock}
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </section>
        )}

        {canDelete ? (
          <section className={card}>
            <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.deleteTitle}</h2>
            <div className="mt-xs flex flex-col gap-sm">
              <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.deleteBody}</p>
              <MeetPlanNote dict={dict} />
            </div>
            {confirmingDelete ? (
              <button
                type="button"
                className={`mt-lg ${primaryButton}`}
                disabled={busy}
                data-testid="meet-delete-confirm"
                onClick={() =>
                  void run('meet.profile.delete', async (key) => {
                    await meetProfileRepository.deleteMeetProfile(key);
                    setConfirmingDelete(false);
                    setNotice(t.deleted);
                  })
                }
              >
                {t.deleteConfirm}
              </button>
            ) : (
              <button
                type="button"
                className={`mt-lg ${secondaryButton}`}
                data-testid="meet-delete"
                onClick={() => setConfirmingDelete(true)}
              >
                {t.deleteTitle}
              </button>
            )}
          </section>
        ) : null}
      </div>
    );
  }

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.accountTitle}</h1>
      <p className="mt-xs text-body-large text-ink-secondary dark:text-ink-dark-secondary">{t.accountBody}</p>
      {error ? (
        <p role="alert" className="mt-lg text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
      <div className="mt-xl">{body}</div>
    </div>
  );
}
