'use client';

import { useEffect, useRef, useState, type ReactNode } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { codesInScope } from '@/lib/access';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { formatMoney } from '@/lib/money';
import {
  heldPayoutId,
  problemBar,
  problemFacts,
  problemTextKey,
  transferReference,
  type ProblemFact,
} from '@/lib/paymentProblems';
import {
  financeRepository,
  isAppError,
  type FinanceFilter,
  type FinanceSummaryRow,
  type PaymentException,
} from '@/lib/repositories';
import { FINANCE_MAX_WINDOW_DAYS, RESOLUTION_MAX, RESOLUTION_MIN } from '@/mocks/repos/finance';
import type { Money } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { DataTable, type Column } from '@/components/DataTable';
import { Modal } from '@/components/Modal';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';
import { inputClass, labelClass, panelClass, primaryButton, secondaryButton } from '../_form';
import { useSensitiveAction } from '../config/useSensitiveAction';

const COUNTRIES = Object.keys(dict.finance.countries).filter((c) => c !== 'all');

/** YYYY-MM-DD in the browser's own calendar. */
function isoDate(date: Date): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

function defaultWindow(): { from: string; to: string } {
  const today = new Date();
  const from = new Date(today);
  from.setDate(from.getDate() - 30);
  return { from: isoDate(from), to: isoDate(today) };
}

function windowIsValid(from: string, to: string): boolean {
  const span = (Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000;
  return Number.isFinite(span) && span >= 0 && span <= FINANCE_MAX_WINDOW_DAYS;
}

/** Integer-only formatting; an unknown currency shows raw minor units rather than a guess. */
function fmt(money: Money): string {
  try {
    return formatMoney(money);
  } catch {
    return `${money.amountMinor} ${money.currency} (minor units)`;
  }
}

function countryName(code: string): string {
  return (dict.finance.countries as Record<string, string>)[code] ?? code;
}

function Line({
  label,
  value,
  hint,
  strong = false,
}: {
  label: string;
  value: string;
  hint?: string;
  strong?: boolean;
}) {
  return (
    <div className="flex flex-col gap-xs py-xs">
      <div className="flex flex-wrap items-baseline justify-between gap-md">
        <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {label}
        </span>
        <span
          className={`${strong ? 'text-title-medium' : 'text-body-medium'} tabular-nums text-ink-primary dark:text-ink-dark-primary`}
        >
          {value}
        </span>
      </div>
      {hint ? (
        <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{hint}</span>
      ) : null}
    </div>
  );
}

function Section({ title, note, children }: { title: string; note?: string; children: ReactNode }) {
  return (
    <div className="flex flex-col gap-xs">
      <h4 className="text-label-large text-ink-primary dark:text-ink-dark-primary">{title}</h4>
      {note ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{note}</p>
      ) : null}
      <div className="divide-y divide-outline dark:divide-outline-dark">{children}</div>
    </div>
  );
}

// Every figure is the server's, net included: the console adds nothing up itself. The two
// revenue streams stay apart because they come from different people, the service charge from
// customers and the commission from providers' earnings.
function SummaryCard({ row }: { row: FinanceSummaryRow }) {
  const s = dict.finance.summary;
  return (
    <section className={panelClass} aria-label={`${countryName(row.country)} ${row.currency}`}>
      <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
        {countryName(row.country)} · {row.currency}
      </h3>
      <div className="flex flex-col gap-lg">
        <Section title={s.sections.collections}>
          <Line label={s.payments} value={String(row.paymentsCount)} />
          <Line label={s.collected} value={fmt(row.collected)} hint={s.collectedHint} />
          <Line label={s.serviceCharge} value={fmt(row.serviceCharge)} hint={s.serviceChargeHint} />
          <Line label={s.gatewayFees} value={fmt(row.gatewayFees)} hint={s.gatewayFeesHint} />
          <Line label={s.commission} value={fmt(row.commission)} hint={s.commissionHint} />
          <Line label={s.providerShare} value={fmt(row.providerShare)} hint={s.providerShareHint} />
          <Line label={s.refunded} value={fmt(row.refunded)} hint={s.refundedHint} />
        </Section>
        <Section title={s.sections.revenue} note={s.revenueNote}>
          <Line
            label={s.commissionRevenue}
            value={fmt(row.commissionRevenue)}
            hint={s.commissionRevenueHint}
          />
          <Line
            label={s.serviceChargeRevenue}
            value={fmt(row.serviceChargeRevenue)}
            hint={s.serviceChargeRevenueHint}
          />
          <Line
            label={s.processingFees}
            value={fmt(row.processingFees)}
            hint={s.processingFeesHint}
          />
          <Line label={s.netRevenue} value={fmt(row.netRevenue)} hint={s.netRevenueHint} strong />
        </Section>
        <Section title={s.sections.payouts}>
          <Line
            label={s.payoutsSucceeded}
            value={`${row.payoutsSucceededCount} · ${fmt(row.payoutsSucceeded)}`}
          />
          <Line label={s.payoutsFailed} value={String(row.payoutsFailedCount)} />
          <Line label={s.payoutsInFlight} value={fmt(row.payoutsInFlight)} />
        </Section>
        <Section title={s.sections.now}>
          <Line label={s.heldNow} value={fmt(row.heldNow)} hint={s.heldNowHint} />
          <Line label={s.openExceptions} value={String(row.openExceptions)} />
        </Section>
      </div>
    </section>
  );
}

/** What a problem is called, what to do about it, and what closing it sets free. */
function problemWords(row: PaymentException): {
  label: string;
  instruction?: string;
  resolveWarning?: string;
} {
  const e = dict.finance.exceptions;
  const key = problemTextKey(row.kind, row.detail);
  return {
    label: (e.kinds as Record<string, string>)[row.kind] ?? `${e.unknownKind}: ${row.kind}`,
    instruction: (e.explanations as Record<string, string>)[key],
    resolveWarning: (e.resolveWarnings as Record<string, string>)[key],
  };
}

function FactValue({ fact, currency }: { fact: ProblemFact; currency: string | undefined }) {
  if (fact.key === 'job') {
    return (
      <Link
        href={`/jobs/${encodeURIComponent(fact.value)}`}
        className="font-mono text-brand-primary underline-offset-2 hover:underline dark:text-brand-secondary"
      >
        {fact.value}
      </Link>
    );
  }
  if (fact.key === 'reason') {
    const words = (dict.finance.exceptions.reasons as Record<string, string>)[fact.value];
    return words ? (
      <>
        {words} (<span className="font-mono">{fact.value}</span>)
      </>
    ) : (
      <span className="font-mono">{fact.value}</span>
    );
  }
  if (fact.amountMinor !== undefined && currency) {
    return <>{fmt({ amountMinor: fact.amountMinor, currency })}</>;
  }
  if (fact.key === 'openedAgain') {
    const at = new Date(fact.value);
    return <>{Number.isNaN(at.getTime()) ? fact.value : formatDateTime(at)}</>;
  }
  return fact.key === 'why' || fact.key === 'lastNote' ? (
    <>{fact.value}</>
  ) : (
    <span className="font-mono">{fact.value}</span>
  );
}

function ProblemFacts({ row }: { row: PaymentException }) {
  const facts = problemFacts(row.kind, row.detail);
  if (facts.length === 0) return null;
  return (
    <dl className="flex flex-col gap-xs text-body-small">
      {facts.map((fact) => (
        <div key={fact.key} className="flex flex-wrap gap-xs">
          <dt className="text-ink-secondary dark:text-ink-dark-secondary">
            {dict.finance.exceptions.facts[fact.key]}:
          </dt>
          <dd className="min-w-0 break-words text-ink-primary dark:text-ink-dark-primary">
            <FactValue fact={fact} currency={row.amount?.currency} />
          </dd>
        </div>
      ))}
    </dl>
  );
}

/** Three refusals mean something else here than they do elsewhere in the console. */
function refusalText(error: unknown, releasing: boolean): string {
  const e = dict.finance.exceptions;
  if (!releasing && isAppError(error, 'ERR_PAYMENT_NOT_FOUND')) return e.alreadyResolved;
  if (releasing && isAppError(error, 'ERR_ILLEGAL_TRANSITION')) return e.release.notHeld;
  if (releasing && isAppError(error, 'ERR_PERMISSION_DENIED')) return e.release.notYou;
  return errorText(error);
}

/** What to do before a payout is released, or the provider can be paid twice (RB-04). */
function ReleaseSteps({ payoutId }: { payoutId: string }) {
  const r = dict.finance.exceptions.release;
  const reference = transferReference(payoutId);
  return (
    <>
      <ol className="flex list-decimal flex-col gap-sm pl-lg text-body-medium text-ink-primary dark:text-ink-dark-primary">
        <li>{r.fixFirst}</li>
        <li>
          {r.lookFirst}{' '}
          <span className="break-words font-mono text-body-small">{reference}</span>{' '}
          <CopyButton text={reference} label={dict.common.copy} copiedLabel={dict.common.copied} />
        </li>
        <li>{r.stopIf}</li>
        <li>{r.goOnIf}</li>
      </ol>
      <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{r.next}</p>
    </>
  );
}

export function FinanceClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayRead = role !== undefined && can(role, 'payments.read');
  const mayResolve = role !== undefined && can(role, 'payments.approve');

  // Draft inputs vs the applied filter: the query runs only on Apply.
  const [draft, setDraft] = useState(() => ({ ...defaultWindow(), country: '' }));
  const [filter, setFilter] = useState<FinanceFilter>(() => defaultWindow());
  const draftValid = windowIsValid(draft.from, draft.to);

  const summaryQuery = useQuery({
    queryKey: ['finance', 'summary', filter],
    queryFn: () => financeRepository.financeSummary(filter),
    enabled: mayRead,
  });
  const exceptionsQuery = useQuery({
    queryKey: ['finance', 'exceptions'],
    queryFn: () => financeRepository.listPaymentExceptions(),
    enabled: mayRead,
  });

  const [resolving, setResolving] = useState<PaymentException | null>(null);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [resolveError, setResolveError] = useState<string | null>(null);
  const { runSensitive, reauthModal } = useSensitiveAction();
  // One key for each payout until it is released: a try whose answer was lost is the same one,
  // also when the dialog was closed in between.
  const releaseKeys = useRef<Record<string, string>>({});
  const payoutId = resolving ? heldPayoutId(resolving.kind, resolving.detail) : undefined;

  useEffect(() => {
    const error = summaryQuery.error ?? exceptionsQuery.error;
    if (error && isSessionError(error)) router.replace('/sign-in');
  }, [summaryQuery.error, exceptionsQuery.error, router]);

  const ex = dict.finance.exceptions;

  const openResolve = (row: PaymentException) => {
    setResolving(row);
    setNote('');
    setResolveError(null);
  };

  const submitResolve = async () => {
    if (!resolving) return;
    const trimmed = note.trim();
    if (trimmed.length < RESOLUTION_MIN) {
      setResolveError(ex.noteTooShort);
      return;
    }
    setBusy(true);
    setResolveError(null);
    const result = await runSensitive('payments.approve', () =>
      payoutId === undefined
        ? financeRepository.resolvePaymentException(resolving.id, trimmed)
        : financeRepository.releasePayout(
            payoutId,
            trimmed,
            (releaseKeys.current[payoutId] ??= newIdempotencyKey()),
          ),
    );
    setBusy(false);
    // After a refusal too: somebody else may have dealt with it first.
    void queryClient.invalidateQueries({ queryKey: ['finance'] });
    if (result.ok) {
      if (payoutId !== undefined) delete releaseKeys.current[payoutId];
      setResolving(null);
    } else if (result.error !== null) {
      setResolveError(refusalText(result.error, payoutId !== undefined));
    }
  };

  const columns: Column<PaymentException>[] = [
    {
      key: 'kind',
      label: ex.columns.kind,
      render: (row) => {
        const { label, instruction } = problemWords(row);
        return (
          <div className="flex max-w-md flex-col gap-xs">
            <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{label}</span>
            {instruction ? (
              <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {instruction}
              </span>
            ) : null}
            <ProblemFacts row={row} />
          </div>
        );
      },
    },
    {
      key: 'amount',
      label: ex.columns.amount,
      render: (row) => (
        <>
          {row.amount ? fmt(row.amount) : ex.noAmount}
          {row.place?.kind === 'yours' && row.place.country ? (
            <span className="block text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {countryName(row.place.country)}
            </span>
          ) : null}
        </>
      ),
      className: 'tabular-nums',
    },
    {
      key: 'reference',
      label: ex.columns.reference,
      render: (row) => (
        <span className="font-mono text-body-small">
          {row.reference}
          <span className="block text-ink-secondary dark:text-ink-dark-secondary">{row.gateway}</span>
        </span>
      ),
    },
    { key: 'created', label: ex.columns.created, render: (row) => formatDateTime(row.createdAt) },
    {
      key: 'status',
      label: ex.columns.status,
      render: (row) =>
        row.resolvedAt ? (
          <div className="flex max-w-xs flex-col gap-xs">
            <StatusChip label={ex.resolved} tone="success" />
            <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {ex.resolvedBy} {row.resolvedBy ?? '—'}, {formatDateTime(row.resolvedAt)}
            </span>
            {row.resolution ? (
              <span className="text-body-small text-ink-primary dark:text-ink-dark-primary">
                {row.resolution}
              </span>
            ) : null}
          </div>
        ) : (
          <StatusChip label={ex.open} tone="warning" />
        ),
    },
    {
      key: 'action',
      label: ex.columns.action,
      render: (row) => {
        if (row.resolvedAt || !mayResolve) return null;
        const bar = problemBar(row.place, sessionQuery.data?.admin.countryScope ?? null);
        return bar ? (
          <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {ex.bars[bar]}
          </span>
        ) : (
          <button type="button" className={secondaryButton} onClick={() => openResolve(row)}>
            {heldPayoutId(row.kind, row.detail) === undefined ? ex.resolveCta : ex.release.cta}
          </button>
        );
      },
    },
  ];

  if (sessionQuery.isPending) return <StateBlock variant="loading" />;
  if (!mayRead) {
    // Defense in depth: the nav hides this module, and the server re-checks.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  const f = dict.finance.filters;
  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-col gap-xs">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.finance.title}
        </h1>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {dict.finance.subtitle}
        </p>
      </div>

      <form
        className="flex flex-wrap items-end gap-md"
        onSubmit={(e) => {
          e.preventDefault();
          if (!draftValid) return;
          setFilter({ from: draft.from, to: draft.to, country: draft.country || undefined });
        }}
      >
        <label className="flex flex-col gap-xs">
          <span className={labelClass}>{f.from}</span>
          <input
            type="date"
            className={inputClass}
            value={draft.from}
            max={draft.to}
            onChange={(e) => setDraft({ ...draft, from: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-xs">
          <span className={labelClass}>{f.to}</span>
          <input
            type="date"
            className={inputClass}
            value={draft.to}
            min={draft.from}
            onChange={(e) => setDraft({ ...draft, to: e.target.value })}
          />
        </label>
        <label className="flex flex-col gap-xs">
          <span className={labelClass}>{f.country}</span>
          <select
            className={inputClass}
            value={draft.country}
            onChange={(e) => setDraft({ ...draft, country: e.target.value })}
          >
            <option value="">{dict.finance.countries.all}</option>
            {codesInScope(COUNTRIES, sessionQuery.data?.admin.countryScope).map((c) => (
              <option key={c} value={c}>
                {countryName(c)}
              </option>
            ))}
          </select>
        </label>
        <button type="submit" className={primaryButton} disabled={!draftValid}>
          {f.apply}
        </button>
        {!draftValid ? (
          <p role="alert" className="w-full text-body-small text-error dark:text-error-dark">
            {f.windowTooLong}
          </p>
        ) : null}
      </form>

      <section className="flex flex-col gap-md">
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
          {dict.finance.summary.title}
        </h2>
        {summaryQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : summaryQuery.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(summaryQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void summaryQuery.refetch()}
          />
        ) : summaryQuery.data.length === 0 ? (
          <StateBlock variant="empty" emptyTitle={dict.finance.summary.empty} />
        ) : (
          <div className="grid grid-cols-1 gap-lg lg:grid-cols-2">
            {summaryQuery.data.map((row) => (
              <SummaryCard key={`${row.country}-${row.currency}`} row={row} />
            ))}
          </div>
        )}
      </section>

      <section className="flex flex-col gap-md">
        <div className="flex flex-col gap-xs">
          <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{ex.title}</h2>
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {ex.subtitle}
          </p>
        </div>
        {exceptionsQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : exceptionsQuery.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(exceptionsQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void exceptionsQuery.refetch()}
          />
        ) : (
          <DataTable
            columns={columns}
            rows={exceptionsQuery.data}
            keyOf={(row) => row.id}
            emptyTitle={ex.empty}
          />
        )}
      </section>

      <Modal
        open={resolving !== null}
        onClose={() => (busy ? undefined : setResolving(null))}
        title={payoutId === undefined ? ex.resolveTitle : ex.release.title}
        closeLabel={dict.common.close}
      >
        {resolving ? (
          <form
            className="flex flex-col gap-md"
            onSubmit={(e) => {
              e.preventDefault();
              void submitResolve();
            }}
          >
            <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              {problemWords(resolving).label} · <span className="font-mono">{resolving.reference}</span>
              {resolving.amount ? ` · ${fmt(resolving.amount)}` : ''}
            </p>
            {payoutId !== undefined ? (
              <ReleaseSteps payoutId={payoutId} />
            ) : problemWords(resolving).resolveWarning ? (
              <p
                role="note"
                className="rounded-md bg-warning/10 p-md text-body-medium text-ink-primary dark:bg-warning-dark/20 dark:text-ink-dark-primary"
              >
                {problemWords(resolving).resolveWarning}
              </p>
            ) : null}
            <label className="flex flex-col gap-xs">
              <span className={labelClass}>
                {payoutId === undefined ? ex.noteLabel : ex.release.noteLabel}
              </span>
              <textarea
                className={inputClass}
                rows={4}
                maxLength={RESOLUTION_MAX}
                value={note}
                onChange={(e) => setNote(e.target.value)}
                required
              />
              <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {ex.noteHint}
              </span>
            </label>
            {resolveError ? (
              <p role="alert" className="text-body-small text-error dark:text-error-dark">
                {resolveError}
              </p>
            ) : null}
            <div className="flex flex-wrap justify-end gap-md">
              <button
                type="button"
                className={secondaryButton}
                disabled={busy}
                onClick={() => setResolving(null)}
              >
                {ex.cancelCta}
              </button>
              <button
                type="submit"
                className={primaryButton}
                disabled={busy || note.trim().length < RESOLUTION_MIN}
              >
                {payoutId === undefined ? ex.confirmCta : ex.release.cta}
              </button>
            </div>
          </form>
        ) : null}
      </Modal>
      {reauthModal}
    </div>
  );
}
