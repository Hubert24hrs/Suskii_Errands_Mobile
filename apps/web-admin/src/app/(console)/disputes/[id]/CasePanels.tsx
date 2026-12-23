'use client';

// What a dispute officer weighs before deciding: both sides' evidence and staff's, the job's own
// photos, what the platform recorded, each side's record on other disputes, the questions asked
// and the staff notes. Every panel reads its own RPC, so one that fails does not take the
// others with it.

import { useRef, useState, type ReactNode } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { disputeRepository } from '@/lib/repositories';
import type { DisputeCase, DisputePartyRecord, StoredFile } from '@/mocks/types';
import { MoneyText } from '@/components/MoneyText';
import { useFileUrl } from '@/components/PrivatePicture';
import { StateBlock } from '@/components/StateBlock';
import { errorText, formatDateTime } from '../../_shared';
import { disputeResolutionKeyLabel } from '../_shared';

const cardClass =
  'rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';
const muted = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const inputClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';

function Panel({ title, testId, children }: { title: string; testId: string; children: ReactNode }) {
  return (
    <section className={cardClass} data-testid={testId}>
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{title}</h2>
      <div className="mt-md">{children}</div>
    </section>
  );
}

function PanelState({ query }: { query: { isPending: boolean; isError: boolean; error: unknown } }) {
  if (query.isPending) return <StateBlock variant="loading" />;
  if (query.isError) {
    return (
      <p role="alert" className="text-body-small text-error dark:text-error-dark">
        {errorText(query.error)}
      </p>
    );
  }
  return null;
}

/** What a case's buckets take. Nothing else is opened: its page would run as one of the console's. */
const PICTURES = ['image/jpeg', 'image/png', 'image/webp'];
const PDF = 'application/pdf';

const thumbClass =
  'flex h-32 w-32 items-center justify-center rounded-md border border-dashed border-outline p-sm text-center text-body-small text-ink-secondary dark:border-outline-dark dark:text-ink-dark-secondary';

/** A file of the case, small, and as large as it is in a tab of its own when it is pressed. */
function Thumb({ file, label }: { file?: StoredFile; label: string }) {
  const query = useQuery({
    queryKey: ['disputes', 'file', file?.bucket, file?.path],
    queryFn: () => disputeRepository.openFile(file!),
    enabled: file !== undefined,
    staleTime: Infinity,
    // Somebody's picture, so it leaves the page's memory with the page.
    gcTime: 0,
  });
  const url = useFileUrl(query.data);
  if (query.isError) {
    return (
      <button type="button" className={thumbClass} onClick={() => void query.refetch()}>
        <span>
          {errorText(query.error)} <span className="underline">{dict.common.retry}</span>
        </span>
      </button>
    );
  }
  if (file && (query.isPending || (query.data && !url))) {
    return <span className={thumbClass}>{dict.common.loading}</span>;
  }
  const type = query.data?.type ?? '';
  if (!url || (type !== PDF && !PICTURES.includes(type))) {
    return <span className={thumbClass}>{dict.disputes.detail.fileUnavailable}</span>;
  }
  return (
    <a href={url} target="_blank" rel="noreferrer" className="block w-fit" aria-label={label}>
      {type === PDF ? (
        <span className={`${thumbClass} underline`}>{dict.jobs.chat.openFile}</span>
      ) : (
        <img
          src={url}
          alt={label}
          className="h-32 w-32 rounded-md border border-outline object-cover dark:border-outline-dark"
        />
      )}
    </a>
  );
}

export function EvidenceGallery({ dispute }: { dispute: DisputeCase }) {
  const d = dict.disputes.detail;
  const query = useQuery({
    queryKey: ['disputes', 'evidence', dispute.id],
    queryFn: () => disputeRepository.getEvidence(dispute.id),
  });
  const parties = ['customer', 'provider', 'staff'] as const;
  return (
    <Panel title={d.evidenceTitle} testId="dispute-evidence-gallery">
      <PanelState query={query} />
      {query.data && query.data.length === 0 ? <p className={muted}>{d.galleryEmpty}</p> : null}
      {query.data && query.data.length > 0 ? (
        <div className="flex flex-col gap-lg">
          {parties.map((party) => {
            const items = query.data.filter((e) => e.party === party);
            if (items.length === 0) return null;
            return (
              <div key={party} className="flex flex-col gap-sm">
                <h3 className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                  {d.galleryParty[party]} ({items.length})
                </h3>
                <div className="flex flex-wrap gap-md">
                  {items.map((item) =>
                    item.kind === 'note' ? (
                      <div
                        key={item.id}
                        className="w-full rounded-md bg-surface-muted p-md dark:bg-surface-dark-muted"
                      >
                        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
                          {item.note}
                        </p>
                        <p className={muted}>{formatDateTime(item.createdAt)}</p>
                      </div>
                    ) : (
                      <div key={item.id} className="flex flex-col gap-xs">
                        <Thumb file={item.file} label={`${item.kind} ${formatDateTime(item.createdAt)}`} />
                        <span className={muted}>
                          {item.kind} · {formatDateTime(item.createdAt)}
                        </span>
                        {item.note ? <span className={muted}>{item.note}</span> : null}
                      </div>
                    ),
                  )}
                </div>
              </div>
            );
          })}
        </div>
      ) : null}
    </Panel>
  );
}

export function ProofPhotos({ dispute }: { dispute: DisputeCase }) {
  const d = dict.disputes.detail;
  const query = useQuery({
    queryKey: ['disputes', 'proofs', dispute.jobId],
    queryFn: () => disputeRepository.getProofPhotos(dispute.jobId),
  });
  return (
    <Panel title={d.proofsTitle} testId="dispute-proofs">
      <PanelState query={query} />
      {query.data && query.data.length === 0 ? <p className={muted}>{d.proofsEmpty}</p> : null}
      {query.data && query.data.length > 0 ? (
        <div className="flex flex-wrap gap-md">
          {query.data.map((p) => (
            <div key={p.id} className="flex flex-col gap-xs">
              <Thumb file={p.file} label={p.kind} />
              <span className={muted}>
                {p.kind}
                {p.capturedAt ? ` · ${formatDateTime(p.capturedAt)}` : ''}
              </span>
            </div>
          ))}
        </div>
      ) : null}
    </Panel>
  );
}

const TIMESTAMP_KEY = /(_at|_due_at)$/;

function factValue(key: string, value: unknown): string {
  if (value === null || value === undefined) return '';
  if (typeof value === 'boolean') return value ? '✓' : '✗';
  if (typeof value === 'string' && TIMESTAMP_KEY.test(key)) {
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? value : formatDateTime(date);
  }
  if (typeof value === 'object') return JSON.stringify(value);
  return String(value);
}

/** An amount in minor units of the job's currency, as every `*_minor` key the backend sends is. */
const MINOR_KEY = /_minor$/;

function minorUnits(value: unknown): number | null {
  if (typeof value === 'number' && Number.isInteger(value)) return value;
  if (typeof value === 'string' && /^-?\d+$/.test(value)) return Number(value);
  return null;
}

function humanKey(key: string): string {
  const words = key.replace(MINOR_KEY, '').replace(/_/g, ' ');
  return words.charAt(0).toUpperCase() + words.slice(1);
}

/** A money key reads as money in the job's currency, which knows its own exponent (RWF has none). */
function FactValue({ name, value, currency }: { name: string; value: unknown; currency?: string }) {
  const minor = MINOR_KEY.test(name) ? minorUnits(value) : null;
  if (minor !== null && currency) return <MoneyText amountMinor={minor} currency={currency} />;
  return <>{factValue(name, value)}</>;
}

/** One section's known values; a key the backend did not send, or sent empty, is skipped. */
function FactRows({ values, currency }: { values: Record<string, unknown>; currency?: string }) {
  const rows = Object.entries(values).filter(
    ([, v]) => v !== null && v !== undefined && typeof v !== 'object',
  );
  const nested = Object.entries(values).filter(
    ([, v]) => v !== null && typeof v === 'object' && !Array.isArray(v),
  );
  return (
    <>
      {rows.length > 0 ? (
        <dl className="grid grid-cols-1 gap-x-lg gap-y-xs sm:grid-cols-2">
          {rows.map(([key, value]) => (
            <div key={key} className="flex flex-wrap justify-between gap-sm">
              <dt className={muted}>{humanKey(key)}</dt>
              <dd className="text-body-small text-ink-primary dark:text-ink-dark-primary">
                <FactValue name={key} value={value} currency={currency} />
              </dd>
            </div>
          ))}
        </dl>
      ) : null}
      {nested.map(([key, value]) => (
        <div key={key} className="mt-sm">
          <p className="text-label-medium text-ink-primary dark:text-ink-dark-primary">
            {humanKey(key)}
          </p>
          <FactRows values={value as Record<string, unknown>} currency={currency} />
        </div>
      ))}
    </>
  );
}

export function CaseFacts({ dispute }: { dispute: DisputeCase }) {
  const d = dict.disputes.detail;
  const query = useQuery({
    queryKey: ['disputes', 'facts', dispute.id],
    queryFn: () => disputeRepository.getCaseFacts(dispute.id),
  });
  const labels = d.factSections as Record<string, string>;
  const sections = query.data ? Object.entries(query.data.sections) : [];
  // Every amount in the facts is in the job's currency.
  const job = query.data?.sections['job'];
  const jobCurrency =
    job !== null && typeof job === 'object' && !Array.isArray(job) && typeof job['currency'] === 'string'
      ? job['currency']
      : dispute.heldAmount.currency;
  return (
    <>
      <Panel title={d.factsTitle} testId="dispute-case-facts">
        <PanelState query={query} />
        {query.data && sections.length === 0 ? <p className={muted}>{d.factsEmpty}</p> : null}
        <div className="flex flex-col gap-lg">
          {sections.map(([key, value]) => (
            <div key={key}>
              <h3 className="text-label-large text-ink-primary dark:text-ink-dark-primary">
                {labels[key] ?? humanKey(key)}
              </h3>
              {Array.isArray(value) ? (
                value.length === 0 ? (
                  <p className={muted}>{d.factsEmpty}</p>
                ) : (
                  <ul className="mt-xs flex flex-col gap-sm">
                    {value.map((entry, i) => (
                      <li key={i} className="rounded-md bg-surface-muted p-sm dark:bg-surface-dark-muted">
                        {entry !== null && typeof entry === 'object' ? (
                          <FactRows
                            values={entry as Record<string, unknown>}
                            currency={jobCurrency}
                          />
                        ) : (
                          <span className={muted}>{String(entry)}</span>
                        )}
                      </li>
                    ))}
                  </ul>
                )
              ) : (
                <div className="mt-xs">
                  <FactRows values={value} currency={jobCurrency} />
                </div>
              )}
            </div>
          ))}
        </div>
      </Panel>
      <Panel title={d.infoListTitle} testId="dispute-info-requests">
        {query.data && query.data.infoRequests.length === 0 ? (
          <p className={muted}>{dict.common.emptyGeneric}</p>
        ) : null}
        <ul className="flex flex-col gap-sm">
          {(query.data?.infoRequests ?? []).map((r) => (
            <li key={r.id} className="rounded-md bg-surface-muted p-md dark:bg-surface-dark-muted">
              <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{r.message}</p>
              <p className={muted}>
                {d.galleryParty[r.party]} · {formatDateTime(r.createdAt)}
                {r.dueAt ? ` · ${formatDateTime(r.dueAt)}` : ''}
              </p>
            </li>
          ))}
        </ul>
      </Panel>
      <Panel title={d.staffNotesTitle} testId="dispute-staff-notes">
        {query.data && query.data.staffNotes.length === 0 ? (
          <p className={muted}>{d.staffNotesEmpty}</p>
        ) : null}
        <ul className="flex flex-col gap-sm">
          {(query.data?.staffNotes ?? []).map((n, i) => (
            <li key={i} className="rounded-md bg-surface-muted p-md dark:bg-surface-dark-muted">
              <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{n.note}</p>
              <p className={muted}>
                {n.kind} · {n.authorId ?? ''} · {formatDateTime(n.createdAt)}
              </p>
            </li>
          ))}
        </ul>
      </Panel>
    </>
  );
}

function RecordColumn({ title, record }: { title: string; record: DisputePartyRecord }) {
  const h = dict.disputes.detail.history;
  const line = (label: string, value: ReactNode) => (
    <div className="flex flex-wrap justify-between gap-sm py-xs">
      <span className={muted}>{label}</span>
      <span className="text-body-small text-ink-primary dark:text-ink-dark-primary">{value}</span>
    </div>
  );
  const outcomes = Object.entries(record.outcomes);
  return (
    <div className="flex flex-col">
      <h3 className="text-label-large text-ink-primary dark:text-ink-dark-primary">{title}</h3>
      {line(h.jobsCompleted, record.jobsCompleted)}
      {line(h.disputesOpened, record.disputesOpened)}
      {line(h.disputesAgainst, record.disputesAgainst)}
      {record.disputesOpenedByStaff !== undefined
        ? line(h.disputesOpenedByStaff, record.disputesOpenedByStaff)
        : null}
      {line(h.faultsFound, record.faultsFound)}
      {line(
        h.refundsTotal,
        record.refundsTotal.currency ? (
          <MoneyText
            amountMinor={record.refundsTotal.amountMinor}
            currency={record.refundsTotal.currency}
          />
        ) : (
          record.refundsTotal.amountMinor
        ),
      )}
      {outcomes.length > 0
        ? line(
            h.outcomes,
            outcomes.map(([key, count]) => `${disputeResolutionKeyLabel(key)}: ${count}`).join(', '),
          )
        : null}
    </div>
  );
}

export function PartyHistory({ dispute }: { dispute: DisputeCase }) {
  const d = dict.disputes.detail;
  const query = useQuery({
    queryKey: ['disputes', 'history', dispute.id],
    queryFn: () => disputeRepository.getPartyHistory(dispute.id),
  });
  return (
    <Panel title={d.historyTitle} testId="dispute-party-history">
      <PanelState query={query} />
      {query.data ? (
        <div className="grid gap-lg sm:grid-cols-2">
          <RecordColumn title={`${d.galleryParty.customer}: ${dispute.customerName}`} record={query.data.customer} />
          <RecordColumn title={`${d.galleryParty.provider}: ${dispute.providerName}`} record={query.data.provider} />
        </div>
      ) : null}
    </Panel>
  );
}

export function RequestInfoForm({ dispute }: { dispute: DisputeCase }) {
  const d = dict.disputes.detail;
  const queryClient = useQueryClient();
  const [party, setParty] = useState<'customer' | 'provider'>('customer');
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [sent, setSent] = useState(false);
  // One key per question: kept across a retry, dropped once it is sent or the words change.
  const key = useRef<string | null>(null);

  const send = async () => {
    key.current ??= newIdempotencyKey();
    setBusy(true);
    setError(null);
    setSent(false);
    try {
      await disputeRepository.requestInfo(dispute.id, party, message, key.current);
      key.current = null;
      setMessage('');
      setSent(true);
      void queryClient.invalidateQueries({ queryKey: ['disputes'] });
    } catch (e) {
      setError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Panel title={d.infoTitle} testId="dispute-request-info">
      <div className="flex flex-col gap-md">
        <div className="flex flex-col gap-xs">
          <label htmlFor="info-party" className="text-label-large text-ink-primary dark:text-ink-dark-primary">
            {d.infoParty}
          </label>
          <select
            id="info-party"
            value={party}
            onChange={(e) => {
              setParty(e.target.value as 'customer' | 'provider');
              key.current = null;
            }}
            className={inputClass}
          >
            <option value="customer">{`${d.galleryParty.customer}: ${dispute.customerName}`}</option>
            <option value="provider">{`${d.galleryParty.provider}: ${dispute.providerName}`}</option>
          </select>
        </div>
        <div className="flex flex-col gap-xs">
          <label htmlFor="info-message" className="text-label-large text-ink-primary dark:text-ink-dark-primary">
            {d.infoMessage}
          </label>
          <textarea
            id="info-message"
            rows={3}
            value={message}
            onChange={(e) => {
              setMessage(e.target.value);
              key.current = null;
            }}
            className={inputClass}
          />
          <p className={muted}>{d.infoHint}</p>
        </div>
        {error ? (
          <p role="alert" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
        {sent ? (
          <p role="status" className="text-body-small text-success dark:text-success-dark">
            {d.infoSent}
          </p>
        ) : null}
        <div>
          <button
            type="button"
            disabled={busy || message.trim() === ''}
            onClick={() => void send()}
            className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {d.infoSend}
          </button>
        </div>
      </div>
    </Panel>
  );
}
