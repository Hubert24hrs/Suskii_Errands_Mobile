'use client';

import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isAppError, sosRepository } from '@/lib/repositories';
import { isOpenSos, sosActions, telHref } from '@/lib/sos';
import type { FeedState, SosAlertAdmin, SosEmergencyNumber, SosStatus } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { Drawer } from '@/components/Drawer';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';

/** The live feed can be refused or drop, so the list is also read again this often. */
const REFETCH_MS = 10_000;

const STATUS_TONE: Record<SosStatus, 'error' | 'warning' | 'success' | 'neutral'> = {
  active: 'error',
  acknowledged: 'warning',
  dispatched: 'warning',
  resolved: 'success',
  false_alarm: 'neutral',
};

function sosStatusChip(status: SosStatus) {
  return <StatusChip label={dict.sos.statuses[status]} tone={STATUS_TONE[status]} />;
}

const inputClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';

const primaryButton =
  'rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';

const secondaryButton =
  'rounded-md border border-outline px-xl py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';

const mutedText = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';

const sectionTitle = 'text-label-large text-ink-primary dark:text-ink-dark-primary';

type EmergencyState =
  | { state: 'loading' }
  | { state: 'failed' }
  | { state: 'ready'; numbers: SosEmergencyNumber[] };

function DetailRow({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex flex-wrap justify-between gap-md py-sm">
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{label}</span>
      <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{children}</span>
    </div>
  );
}

function emergencyLabel(key: string): string {
  return (dict.sos.emergency.labels as Record<string, string>)[key] ?? key;
}

function EmergencyNumbers({ country, emergency }: { country: string; emergency: EmergencyState }) {
  if (emergency.state === 'loading') return null;
  if (emergency.state === 'failed') {
    return <p className={mutedText}>{dict.sos.emergency.unavailable}</p>;
  }
  if (emergency.numbers.length === 0) {
    return <p className={mutedText}>{dict.sos.emergency.none.replace('{country}', country)}</p>;
  }
  return (
    <div className="flex flex-col gap-xs">
      <p className={sectionTitle}>{dict.sos.emergency.title.replace('{country}', country)}</p>
      <ul className="flex flex-col gap-xs">
        {emergency.numbers.map((n, i) => (
          <li
            key={`${n.labelKey}-${n.number}-${i}`}
            className="flex flex-wrap justify-between gap-md text-body-medium text-ink-primary dark:text-ink-dark-primary"
          >
            <span>{emergencyLabel(n.labelKey)}</span>
            <span className="font-mono">{n.number}</span>
          </li>
        ))}
      </ul>
      <p className={mutedText}>{dict.sos.emergency.shortCodeNote.replace('{country}', country)}</p>
    </div>
  );
}

type ContactState =
  | { kind: 'idle' }
  | { kind: 'loading' }
  | { kind: 'shown'; phone: string }
  | { kind: 'message'; text: string; retry: boolean };

/**
 * The raiser's number, fetched only on a tap: every call writes an audit row. It is held in this
 * component's state and nowhere else, and the component exists only while the alert is open and
 * its drawer is showing, so closing either drops the number.
 */
function ContactNumber({ alertId, onStale }: { alertId: string; onStale: () => void }) {
  const router = useRouter();
  const [contact, setContact] = useState<ContactState>({ kind: 'idle' });

  const show = () => {
    setContact({ kind: 'loading' });
    void (async () => {
      try {
        const phone = await sosRepository.contactPhone(alertId);
        setContact(
          phone === null
            ? { kind: 'message', text: dict.sos.contact.none, retry: false }
            : { kind: 'shown', phone },
        );
      } catch (e) {
        if (isSessionError(e)) {
          router.replace('/sign-in');
        } else if (isAppError(e, 'ERR_PERMISSION_DENIED')) {
          setContact({ kind: 'message', text: dict.sos.contact.refused, retry: false });
        } else if (isAppError(e, 'ERR_ILLEGAL_TRANSITION')) {
          setContact({ kind: 'message', text: dict.sos.contact.closed, retry: false });
          onStale();
        } else if (isAppError(e, 'ERR_SOS_NOT_FOUND')) {
          setContact({ kind: 'message', text: errorText(e), retry: false });
          onStale();
        } else {
          setContact({ kind: 'message', text: errorText(e), retry: true });
        }
      }
    })();
  };

  const href = contact.kind === 'shown' ? telHref(contact.phone) : undefined;
  const mayAsk =
    contact.kind === 'idle' ||
    contact.kind === 'loading' ||
    (contact.kind === 'message' && contact.retry);

  return (
    <section className="flex flex-col gap-sm">
      <h3 className={sectionTitle}>{dict.sos.contact.label}</h3>
      {contact.kind === 'shown' ? (
        <div className="flex flex-wrap items-center gap-md">
          {href ? (
            <a
              href={href}
              aria-label={dict.sos.contact.callLabel.replace('{number}', contact.phone)}
              className="font-mono text-title-medium text-brand-primary underline"
            >
              {contact.phone}
            </a>
          ) : (
            <span className="font-mono text-title-medium text-ink-primary dark:text-ink-dark-primary">
              {contact.phone}
            </span>
          )}
          <button
            type="button"
            onClick={() => setContact({ kind: 'idle' })}
            className={secondaryButton}
          >
            {dict.sos.contact.hideCta}
          </button>
        </div>
      ) : null}
      {contact.kind === 'shown' ? <p className={mutedText}>{dict.sos.contact.typedNote}</p> : null}
      {contact.kind === 'message' ? (
        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{contact.text}</p>
      ) : null}
      {mayAsk ? (
        <div>
          <button
            type="button"
            disabled={contact.kind === 'loading'}
            onClick={show}
            className={secondaryButton}
          >
            {dict.sos.contact.showCta}
          </button>
        </div>
      ) : null}
      <p className={mutedText}>{dict.sos.contact.hint}</p>
    </section>
  );
}

function freshKeys() {
  return {
    note: newIdempotencyKey(),
    dispatched: newIdempotencyKey(),
    resolved: newIdempotencyKey(),
    false_alarm: newIdempotencyKey(),
  };
}

type NoteAction = keyof ReturnType<typeof freshKeys>;

function AlertDetail({
  alert,
  mayManage,
  mayContact,
  emergency,
  busy,
  onAction,
  onStale,
}: {
  alert: SosAlertAdmin;
  mayManage: boolean;
  mayContact: boolean;
  emergency: EmergencyState;
  busy: boolean;
  onAction: (fn: () => Promise<unknown>, onSuccess?: () => void) => void;
  onStale: () => void;
}) {
  // One key per acknowledge intent; kept for retries, deleted after success.
  const ackKeys = useRef<Record<string, string>>({});
  // One key per intent that carries the note. The server replays a key by alert and status, not
  // by note: an edited note takes new keys, or a retry would replay the first call and drop the
  // new words. No two buttons share a key, which the server would refuse as reused.
  const [note, setNote] = useState('');
  const [keys, setKeys] = useState(freshKeys);

  const open = isOpenSos(alert.status);
  const actions = sosActions(alert.status);
  const country = alert.country === '' ? undefined : countryName(alert.country);

  const send = (action: NoteAction) => {
    const text = note.trim();
    const key = keys[action];
    onAction(
      () => {
        switch (action) {
          case 'note':
            return sosRepository.addNote(alert.id, text, key);
          case 'dispatched':
            return sosRepository.markDispatched(alert.id, text, key);
          case 'resolved':
            return sosRepository.resolve(alert.id, text, key);
          case 'false_alarm':
            return sosRepository.markFalseAlarm(alert.id, text, key);
        }
      },
      () => {
        setNote('');
        setKeys(freshKeys());
      },
    );
  };

  return (
    <div className="flex flex-col gap-lg">
      <div className="flex flex-wrap items-center gap-md">{sosStatusChip(alert.status)}</div>

      <div className="divide-y divide-outline dark:divide-outline-dark">
        <DetailRow label={dict.sos.columns.user}>
          {alert.triggeredBy
            ? `${alert.userName} (${dict.sos.sides[alert.triggeredBy]})`
            : alert.userName}
        </DetailRow>
        {country ? <DetailRow label={dict.sos.columns.country}>{country}</DetailRow> : null}
        <DetailRow label={dict.sos.columns.job}>{alert.jobId || dict.sos.noJob}</DetailRow>
        <DetailRow label={dict.sos.columns.triggered}>{formatDateTime(alert.triggeredAt)}</DetailRow>
        {alert.escalatedAt ? (
          <DetailRow label={dict.sos.escalatedLabel}>{formatDateTime(alert.escalatedAt)}</DetailRow>
        ) : null}
        {alert.acknowledgedByAdminId ? (
          <DetailRow label={dict.sos.acknowledgedLabel}>
            {alert.acknowledgedByAdminId}
            {alert.acknowledgedAt ? ` · ${formatDateTime(alert.acknowledgedAt)}` : ''}
          </DetailRow>
        ) : null}
      </div>

      {open && mayContact ? <ContactNumber alertId={alert.id} onStale={onStale} /> : null}

      <section className="flex flex-col gap-sm rounded-md border border-error/40 bg-error/10 px-md py-sm dark:border-error-dark/40 dark:bg-error-dark/20">
        <p className="text-body-medium text-error dark:text-error-dark">{dict.sos.emergencyGuidance}</p>
        {country ? <EmergencyNumbers country={country} emergency={emergency} /> : null}
      </section>

      <section className="flex flex-col gap-xs">
        <h3 className={sectionTitle}>{dict.sos.location.title}</h3>
        {alert.location ? (
          <p className="font-mono text-body-small text-ink-primary dark:text-ink-dark-primary">
            {alert.location.point.latitude.toFixed(5)}, {alert.location.point.longitude.toFixed(5)}
          </p>
        ) : (
          <p className="text-body-small text-ink-primary dark:text-ink-dark-primary">
            {dict.sos.location.none}
          </p>
        )}
        <p className={mutedText}>{dict.sos.location.note}</p>
      </section>

      {alert.resolutionNote ? (
        <section className="flex flex-col gap-xs">
          <h3 className={sectionTitle}>{dict.sos.notes.title}</h3>
          <p className="whitespace-pre-line text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {alert.resolutionNote}
          </p>
        </section>
      ) : null}

      {!open ? (
        <div className="flex flex-col gap-xs">
          <p className="text-body-medium text-success dark:text-success-dark">
            {alert.status === 'false_alarm' ? dict.sos.falseAlarmNote : dict.sos.resolvedNote}
          </p>
          <p className={mutedText}>{dict.sos.closedNotice}</p>
          {alert.resolvedAt ? <p className={mutedText}>{formatDateTime(alert.resolvedAt)}</p> : null}
        </div>
      ) : mayManage ? (
        <div className="flex flex-col gap-md">
          {actions.acknowledge ? (
            <div>
              <button
                type="button"
                disabled={busy}
                onClick={() =>
                  onAction(async () => {
                    const key = (ackKeys.current[alert.id] ??= newIdempotencyKey());
                    await sosRepository.acknowledge(alert.id, key);
                    delete ackKeys.current[alert.id];
                  })
                }
                className={primaryButton}
              >
                {dict.sos.acknowledgeCta}
              </button>
            </div>
          ) : null}

          <div className="flex flex-col gap-xs">
            <label htmlFor="sos-note" className={sectionTitle}>
              {dict.sos.notes.label}
            </label>
            <textarea
              id="sos-note"
              rows={3}
              value={note}
              onChange={(e) => {
                setNote(e.target.value);
                setKeys(freshKeys());
              }}
              placeholder={dict.sos.notes.placeholder}
              className={inputClass}
            />
            <p className={mutedText}>{dict.sos.notes.hint}</p>
            {actions.acknowledge ? <p className={mutedText}>{dict.sos.notes.acknowledgeFirst}</p> : null}
          </div>
          <div className="flex flex-wrap gap-sm">
            {actions.addNote ? (
              <button
                type="button"
                disabled={busy || note.trim() === ''}
                onClick={() => send('note')}
                className={secondaryButton}
              >
                {dict.sos.addNoteCta}
              </button>
            ) : null}
            {actions.dispatch ? (
              <button
                type="button"
                disabled={busy}
                onClick={() => send('dispatched')}
                className={secondaryButton}
              >
                {dict.sos.dispatchCta}
              </button>
            ) : null}
            <button
              type="button"
              disabled={busy || note.trim() === ''}
              onClick={() => send('resolved')}
              className={primaryButton}
            >
              {dict.sos.resolveCta}
            </button>
            <button
              type="button"
              disabled={busy || note.trim() === ''}
              onClick={() => send('false_alarm')}
              className={secondaryButton}
            >
              {dict.sos.falseAlarmCta}
            </button>
          </div>
          {actions.dispatch ? <p className={mutedText}>{dict.sos.dispatchHint}</p> : null}
          <p className={mutedText}>{dict.sos.closeHint}</p>
        </div>
      ) : null}
    </div>
  );
}

export function SosClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayRead = role !== undefined && can(role, 'sos.read');
  const mayManage = role !== undefined && can(role, 'sos.manage');
  const mayContact = role !== undefined && can(role, 'sos.contact');

  const alertsQuery = useQuery({
    queryKey: ['sos', 'alerts'],
    queryFn: () => sosRepository.listAlerts(),
    enabled: mayRead,
    refetchInterval: REFETCH_MS,
  });

  const [feed, setFeed] = useState<FeedState | 'connecting'>('connecting');

  // Live operations feed: each changed alert is re-read and merged into the query cache, so the
  // banner, table and open drawer stay current. The list is newest first, so a new alert goes on
  // top.
  useEffect(() => {
    if (!mayRead) return;
    setFeed('connecting');
    try {
      return sosRepository.watchAlerts((alert) => {
        queryClient.setQueryData<SosAlertAdmin[]>(['sos', 'alerts'], (current) => {
          if (!current) return current;
          const idx = current.findIndex((a) => a.id === alert.id);
          if (idx === -1) return [alert, ...current];
          const next = [...current];
          next[idx] = alert;
          return next;
        });
      }, setFeed);
    } catch (e) {
      // watchAlerts checks the session synchronously.
      if (isSessionError(e)) router.replace('/sign-in');
      setFeed('offline');
      return undefined;
    }
  }, [mayRead, queryClient, router]);

  useEffect(() => {
    if (alertsQuery.error && isSessionError(alertsQuery.error)) router.replace('/sign-in');
  }, [alertsQuery.error, router]);

  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  // Stable, so the drawer does not pull focus out of the note on every refetch.
  const closeDrawer = useCallback(() => setSelectedId(null), []);
  const refreshQueue = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: ['sos'] });
  }, [queryClient]);

  const runAction = (fn: () => Promise<unknown>, onSuccess?: () => void) => {
    setBusy(true);
    setActionError(null);
    void (async () => {
      try {
        await fn();
        onSuccess?.();
      } catch (e) {
        if (isSessionError(e)) {
          router.replace('/sign-in');
        } else {
          setActionError(errorText(e));
        }
      } finally {
        setBusy(false);
        // Also after a failure: the usual one is that somebody else closed the alert first.
        void queryClient.invalidateQueries({ queryKey: ['sos'] });
      }
    })();
  };

  const alerts = alertsQuery.data ?? [];
  const activeCount = alerts.filter((a) => a.status === 'active').length;
  const selected = alerts.find((a) => a.id === selectedId);
  const alertCountries = [...new Set(alerts.map((a) => a.country).filter((c) => c !== ''))].sort();

  // A country pack changes rarely and names nobody, so its numbers can be kept for a while.
  const numbersQuery = useQuery({
    queryKey: ['countries', 'emergencyNumbers', alertCountries],
    queryFn: () => sosRepository.emergencyNumbers(alertCountries),
    enabled: mayRead && alertCountries.length > 0,
    staleTime: 10 * 60_000,
  });

  const emergencyFor = (country: string): EmergencyState => {
    if (numbersQuery.isError) return { state: 'failed' };
    if (!numbersQuery.data) return { state: 'loading' };
    const numbers = numbersQuery.data[country];
    // No row for the country is a read that came back short, not a pack without numbers.
    return numbers ? { state: 'ready', numbers } : { state: 'failed' };
  };

  const seconds = String(REFETCH_MS / 1000);
  const feedText =
    feed === 'live'
      ? dict.sos.feed.live
      : (feed === 'offline' ? dict.sos.feed.offline : dict.sos.feed.connecting).replace(
          '{seconds}',
          seconds,
        );

  const columns: Column<SosAlertAdmin>[] = [
    { key: 'id', label: dict.sos.columns.id, render: (a) => a.id },
    {
      key: 'user',
      label: dict.sos.columns.user,
      render: (a) => (
        <span>
          <span className="block text-label-large">{a.userName}</span>
          {a.triggeredBy ? (
            <span className="block text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.sos.sides[a.triggeredBy]}
            </span>
          ) : null}
        </span>
      ),
    },
    {
      key: 'country',
      label: dict.sos.columns.country,
      render: (a) => (a.country === '' ? '' : countryName(a.country)),
    },
    { key: 'job', label: dict.sos.columns.job, render: (a) => a.jobId || dict.sos.noJob },
    {
      key: 'triggered',
      label: dict.sos.columns.triggered,
      render: (a) => formatDateTime(a.triggeredAt),
    },
    {
      key: 'status',
      label: dict.sos.columns.status,
      render: (a) => sosStatusChip(a.status),
    },
  ];

  if (sessionQuery.isPending) {
    return <StateBlock variant="loading" />;
  }
  if (!mayRead) {
    // Defense in depth: the nav hides this module, and the repo re-checks.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-col gap-xs">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.sos.title}
        </h1>
        <p
          role="status"
          className={
            feed === 'offline'
              ? 'text-body-small text-warning dark:text-warning-dark'
              : 'text-body-small text-ink-secondary dark:text-ink-dark-secondary'
          }
        >
          {feedText}
        </p>
      </div>

      {activeCount > 0 ? (
        <div
          role="alert"
          className="rounded-lg border border-error bg-error/10 p-lg dark:border-error-dark dark:bg-error-dark/20"
        >
          <p className="text-title-large text-error dark:text-error-dark">
            {dict.sos.activeBannerTitle}
          </p>
          <p className="mt-xs text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.sos.activeBannerBody}
          </p>
        </div>
      ) : null}

      {alertsQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : alertsQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(alertsQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void alertsQuery.refetch()}
        />
      ) : (
        <DataTable
          columns={columns}
          rows={alerts}
          keyOf={(a) => a.id}
          emptyTitle={dict.common.emptyGeneric}
          onRowClick={(a) => {
            setActionError(null);
            setSelectedId(a.id);
          }}
        />
      )}

      <Drawer
        open={selectedId !== null}
        onClose={closeDrawer}
        title={selected?.id ?? ''}
        closeLabel={dict.common.close}
      >
        {selected ? (
          <>
            <AlertDetail
              key={selected.id}
              alert={selected}
              mayManage={mayManage}
              mayContact={mayContact}
              emergency={emergencyFor(selected.country)}
              busy={busy}
              onAction={runAction}
              onStale={refreshQueue}
            />
            {busy ? (
              <p aria-busy="true" className="mt-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.common.loading}
              </p>
            ) : null}
            {actionError ? (
              <p role="alert" className="mt-md text-body-small text-error dark:text-error-dark">
                {actionError}
              </p>
            ) : null}
          </>
        ) : (
          <StateBlock variant="loading" />
        )}
      </Drawer>
    </div>
  );
}
