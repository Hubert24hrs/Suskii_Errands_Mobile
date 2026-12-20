'use client';

import { useEffect, useRef, useState, type ReactNode } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { disputeRepository, isAppError, sessionRepository } from '@/lib/repositories';
import type {
  DisputeCase,
  DisputeFault,
  DisputeResolutionAction,
  DisputeResolutionQuote,
  Money,
} from '@/mocks/types';
import { MoneyText } from '@/components/MoneyText';
import { ReauthModal } from '@/components/ReauthModal';
import { StateBlock } from '@/components/StateBlock';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../../_shared';
import {
  disputeOpenerLabel,
  disputeReasonLabel,
  disputeStatusChip,
  quoteLineLabel,
  resolutionActionLabel,
} from '../_shared';
import { CaseFacts, EvidenceGallery, PartyHistory, ProofPhotos, RequestInfoForm } from './CasePanels';

const FAULTS: DisputeFault[] = ['provider', 'platform', 'customer', 'none'];

const ACTIONS: DisputeResolutionAction[] = [
  'refund_full',
  'refund_partial',
  'release_to_provider',
  'reject',
];

const inputClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';

const cardClass =
  'rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';

function DetailRow({ label, value }: { label: string; value: ReactNode }) {
  return (
    <div className="flex flex-wrap justify-between gap-md py-sm">
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {label}
      </span>
      <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{value}</span>
    </div>
  );
}

function MoneyLine({
  label,
  money,
  hint,
  strong = false,
}: {
  label: string;
  money: Money;
  hint?: string;
  strong?: boolean;
}) {
  return (
    <div className="flex flex-col gap-xs py-sm">
      <div className="flex flex-wrap items-baseline justify-between gap-md">
        <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {label}
        </span>
        <MoneyText
          amountMinor={money.amountMinor}
          currency={money.currency}
          className={`${strong ? 'text-title-medium' : 'text-body-medium'} text-ink-primary dark:text-ink-dark-primary`}
        />
      </div>
      {hint ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{hint}</p>
      ) : null}
    </div>
  );
}

function QuoteGroup({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="flex flex-col gap-xs">
      <h4 className="text-label-large text-ink-primary dark:text-ink-dark-primary">{title}</h4>
      <div className="divide-y divide-outline rounded-lg border border-outline px-lg dark:divide-outline-dark dark:border-outline-dark">
        {children}
      </div>
    </div>
  );
}

// Every figure is the server's. The two refund lines are different numbers on purpose: the
// decision is on the job price, and the customer also gets back the same share of the service
// charge they paid, so `customerRefund` is the one to read out to the customer.
function QuoteCard({ quote }: { quote: DisputeResolutionQuote }) {
  const { quoteGroups, quoteHints } = dict.disputes.detail;
  return (
    <div className="flex flex-col gap-md">
      <div className="flex flex-col gap-xs">
        <h3 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
          {dict.disputes.detail.quoteCardTitle}
        </h3>
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.detail.quoteServerNote}
        </p>
      </div>
      <MoneyLine label={quoteLineLabel('heldForJob')} money={quote.heldForJob} />
      <QuoteGroup title={quoteGroups.customer}>
        <MoneyLine
          label={quoteLineLabel('jobRefund')}
          money={quote.jobRefund}
          hint={quoteHints.jobRefund}
        />
        <MoneyLine label={quoteLineLabel('serviceChargeRefund')} money={quote.serviceChargeRefund} />
        <MoneyLine
          label={quoteLineLabel('customerRefund')}
          money={quote.customerRefund}
          hint={quoteHints.customerRefund}
          strong
        />
      </QuoteGroup>
      <QuoteGroup title={quoteGroups.provider}>
        <MoneyLine
          label={quoteLineLabel('releaseToProvider')}
          money={quote.releaseToProvider}
          strong
        />
        {quote.providerGatewayFee.amountMinor > 0 ? (
          <MoneyLine
            label={quoteLineLabel('providerGatewayFee')}
            money={quote.providerGatewayFee}
          />
        ) : null}
      </QuoteGroup>
      <QuoteGroup title={quoteGroups.platform}>
        <MoneyLine label={quoteLineLabel('commission')} money={quote.commission} />
        <MoneyLine label={quoteLineLabel('serviceChargeKept')} money={quote.serviceChargeKept} />
        {quote.promoFunded.amountMinor > 0 ? (
          <MoneyLine label={quoteLineLabel('promoFunded')} money={quote.promoFunded} />
        ) : null}
      </QuoteGroup>
    </div>
  );
}

function refundStatusLabel(status: 'pending' | 'succeeded' | 'failed'): string {
  return dict.disputes.detail.resolvedRefunds.statuses[status];
}

function ResolutionSection({ dispute }: { dispute: DisputeCase }) {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayResolve = role !== undefined && can(role, 'disputes.resolve');
  // OD-77: whoever opened a review (support, for a stalled job) does not decide it, and
  // resolve_dispute refuses them, super admins included.
  const openedByMe =
    dispute.openedById !== undefined && dispute.openedById === sessionQuery.data?.admin.id;

  const [action, setAction] = useState<DisputeResolutionAction>('refund_full');
  const [percent, setPercent] = useState('50');
  const [note, setNote] = useState('');
  const [partyReason, setPartyReason] = useState('');
  const [fault, setFault] = useState<DisputeFault | ''>('');
  const pct = action === 'refund_partial' ? Number(percent) : undefined;
  const chosenFault = fault === '' ? undefined : fault;

  // Server-computed quote for the chosen action and fault — display only. The same fault goes
  // to resolve_dispute, so what is shown is what is decided.
  const quoteQuery = useQuery({
    queryKey: ['disputes', 'quote', dispute.id, action, pct, chosenFault],
    queryFn: () => disputeRepository.getResolutionQuote(dispute.id, action, pct, chosenFault),
    enabled: mayResolve,
  });

  const [busy, setBusy] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  // One key per (action, percent) resolve intent; kept across the reauth
  // retry, deleted after success so a later resolve is a fresh intent.
  const intentKeys = useRef<Record<string, string>>({});
  const keyFor = (name: string) => (intentKeys.current[name] ??= newIdempotencyKey());

  const [reauthOpen, setReauthOpen] = useState(false);
  const [reauthError, setReauthError] = useState<string | null>(null);
  const pendingAction = useRef<(() => Promise<void>) | null>(null);

  const runAction = async (fn: () => Promise<unknown>, options?: { onSuccess?: () => void }) => {
    setBusy(true);
    setActionError(null);
    try {
      await fn();
      options?.onSuccess?.();
      void queryClient.invalidateQueries({ queryKey: ['disputes'] });
    } catch (e) {
      if (isAppError(e, 'ERR_REAUTH_REQUIRED')) {
        // Sensitive action: re-authenticate, then retry with the SAME key.
        pendingAction.current = () => runAction(fn, options);
        setReauthError(null);
        setReauthOpen(true);
      } else if (isSessionError(e)) {
        router.replace('/sign-in');
      } else {
        setActionError(errorText(e));
      }
    } finally {
      setBusy(false);
    }
  };

  const confirmReauth = async (code: string) => {
    // The real backend verifies the authenticator code (a fresh TOTP
    // challenge); the mock accepts any code and records the purpose.
    try {
      await sessionRepository.reauth('disputes.resolve', code);
      setReauthOpen(false);
      const next = pendingAction.current;
      pendingAction.current = null;
      if (next) await next();
    } catch (e) {
      if (isSessionError(e)) {
        router.replace('/sign-in');
      } else {
        setReauthError(errorText(e));
      }
    }
  };

  if (dispute.resolution) {
    const { resolution } = dispute;
    return (
      <section className={`${cardClass} flex flex-col gap-md`}>
        <div className="flex flex-wrap items-center gap-md">
          {disputeStatusChip(dispute.status)}
          <span className="text-body-large text-ink-primary dark:text-ink-dark-primary">
            {resolutionActionLabel(resolution.action)}
          </span>
        </div>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.detail.resolvedNote}
        </p>
        <div className="divide-y divide-outline dark:divide-outline-dark">
          <MoneyLine
            label={dict.disputes.detail.resolvedRefunds.jobRefund}
            money={resolution.jobRefund}
            hint={dict.disputes.detail.quoteHints.jobRefund}
          />
          {resolution.customerRefund ? (
            <DetailRow
              label={dict.disputes.detail.resolvedRefunds.customerRefund}
              value={
                <>
                  <MoneyText
                    amountMinor={resolution.customerRefund.amount.amountMinor}
                    currency={resolution.customerRefund.amount.currency}
                    className="text-title-medium"
                  />{' '}
                  ({refundStatusLabel(resolution.customerRefund.status)})
                </>
              }
            />
          ) : null}
          {resolution.fault ? (
            <DetailRow
              label={dict.disputes.detail.resolvedFault}
              value={dict.disputes.detail.faults[resolution.fault]}
            />
          ) : null}
          {resolution.partyReason ? (
            <DetailRow
              label={dict.disputes.detail.resolvedPartyReason}
              value={resolution.partyReason}
            />
          ) : null}
          <DetailRow label={dict.payments.approval.approvedBy} value={resolution.byAdminId} />
          <DetailRow label={dict.audit.columns.time} value={formatDateTime(resolution.at)} />
        </div>
      </section>
    );
  }

  if (!mayResolve) return null;

  const intentName = `resolve:${dispute.id}:${action}:${pct ?? ''}:${chosenFault ?? ''}`;

  const resolve = () =>
    runAction(
      () =>
        disputeRepository.resolveDispute(
          dispute.id,
          action,
          {
            partialPercent: pct,
            note: note.trim(),
            partyReason: partyReason.trim(),
            fault: chosenFault,
          },
          keyFor(intentName),
        ),
      {
        onSuccess: () => {
          delete intentKeys.current[intentName];
          setNote('');
          setPartyReason('');
        },
      },
    );

  return (
    <section className={`${cardClass} flex flex-col gap-lg`}>
      <h3 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
        {dict.disputes.detail.quoteCardTitle}
      </h3>

      <div className="flex flex-col gap-xs">
        <label
          htmlFor="resolution-action"
          className="text-label-large text-ink-primary dark:text-ink-dark-primary"
        >
          {dict.common.actions}
        </label>
        <select
          id="resolution-action"
          value={action}
          onChange={(e) => setAction(e.target.value as DisputeResolutionAction)}
          className={inputClass}
        >
          {ACTIONS.map((a) => (
            <option key={a} value={a}>
              {resolutionActionLabel(a)}
            </option>
          ))}
        </select>
      </div>

      {action === 'refund_partial' ? (
        <div className="flex flex-col gap-xs">
          <label
            htmlFor="resolution-percent"
            className="text-label-large text-ink-primary dark:text-ink-dark-primary"
          >
            {dict.disputes.detail.partialAmountLabel}
          </label>
          <input
            id="resolution-percent"
            type="number"
            min={1}
            max={99}
            value={percent}
            onChange={(e) => setPercent(e.target.value)}
            className={inputClass}
          />
        </div>
      ) : null}

      <div className="flex flex-col gap-xs">
        <label
          htmlFor="resolution-fault"
          className="text-label-large text-ink-primary dark:text-ink-dark-primary"
        >
          {dict.disputes.detail.faultLabel}
        </label>
        <select
          id="resolution-fault"
          value={fault}
          onChange={(e) => setFault(e.target.value as DisputeFault | '')}
          className={inputClass}
        >
          <option value="">{dict.disputes.detail.faultUnset}</option>
          {FAULTS.map((f) => (
            <option key={f} value={f}>
              {dict.disputes.detail.faults[f]}
            </option>
          ))}
        </select>
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.detail.faultHint}
        </p>
      </div>

      {quoteQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : quoteQuery.isError ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {errorText(quoteQuery.error)}
        </p>
      ) : (
        <QuoteCard quote={quoteQuery.data} />
      )}

      <div className="flex flex-col gap-xs">
        <label
          htmlFor="resolution-party-reason"
          className="text-label-large text-ink-primary dark:text-ink-dark-primary"
        >
          {dict.disputes.detail.partyReasonLabel}
        </label>
        <textarea
          id="resolution-party-reason"
          rows={3}
          value={partyReason}
          onChange={(e) => setPartyReason(e.target.value)}
          className={inputClass}
        />
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.detail.partyReasonHint}
        </p>
      </div>

      <div className="flex flex-col gap-xs">
        <label
          htmlFor="resolution-note"
          className="text-label-large text-ink-primary dark:text-ink-dark-primary"
        >
          {dict.disputes.detail.noteLabel}
        </label>
        <textarea
          id="resolution-note"
          rows={3}
          value={note}
          onChange={(e) => setNote(e.target.value)}
          placeholder={dict.disputes.detail.noteHint}
          className={inputClass}
        />
      </div>

      {actionError ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {actionError}
        </p>
      ) : null}

      {openedByMe ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.disputes.detail.openedByYou}
        </p>
      ) : null}

      <div>
        <button
          type="button"
          // resolve_dispute requires the staff note; the reason for both sides is optional.
          disabled={busy || openedByMe || quoteQuery.isError || note.trim() === ''}
          title={
            openedByMe
              ? dict.disputes.detail.openedByYou
              : note.trim() === ''
                ? dict.disputes.detail.noteRequired
                : undefined
          }
          onClick={() => void resolve()}
          className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
        >
          {dict.disputes.detail.resolveCta}
        </button>
      </div>

      <ReauthModal
        open={reauthOpen}
        onClose={() => setReauthOpen(false)}
        onConfirm={(code) => void confirmReauth(code)}
        title={dict.auth.reauth.title}
        body={dict.auth.reauth.body}
        codeLabel={dict.auth.mfaCodeLabel}
        confirmLabel={dict.auth.reauth.confirmCta}
        cancelLabel={dict.common.cancel}
        error={reauthError ?? undefined}
      />
    </section>
  );
}

export function DisputeDetailClient({ disputeId }: { disputeId: string }) {
  const router = useRouter();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayRead = role !== undefined && can(role, 'disputes.read');

  const disputeQuery = useQuery({
    queryKey: ['disputes', 'detail', disputeId],
    queryFn: () => disputeRepository.getDispute(disputeId),
    enabled: mayRead,
  });

  useEffect(() => {
    if (disputeQuery.error && isSessionError(disputeQuery.error)) router.replace('/sign-in');
  }, [disputeQuery.error, router]);

  if (sessionQuery.isPending) {
    return <StateBlock variant="loading" />;
  }
  if (!mayRead) {
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  const dispute = disputeQuery.data;

  return (
    <div className="flex flex-col gap-xl">
      <Link
        href="/disputes"
        className="text-body-small text-brand-primary underline-offset-2 transition-colors duration-normal ease-standard hover:underline dark:text-brand-secondary"
      >
        ← {dict.common.back}
      </Link>

      {disputeQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : disputeQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(disputeQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void disputeQuery.refetch()}
        />
      ) : dispute ? (
        <>
          <div className="flex flex-wrap items-center gap-md">
            <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
              {dispute.id}
            </h1>
            {disputeStatusChip(dispute.status)}
          </div>

          <section className={cardClass}>
            <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
              {dict.disputes.detail.partiesTitle}
            </h2>
            <div className="mt-sm divide-y divide-outline dark:divide-outline-dark">
              <DetailRow label={dict.jobs.columns.customer} value={dispute.customerName} />
              <DetailRow label={dict.jobs.columns.provider} value={dispute.providerName} />
              <DetailRow
                label={dict.disputes.columns.job}
                value={
                  <Link
                    href={`/jobs/${dispute.jobId}`}
                    className="text-brand-primary underline-offset-2 transition-colors duration-normal ease-standard hover:underline dark:text-brand-secondary"
                  >
                    {dispute.jobId}
                  </Link>
                }
              />
              <DetailRow
                label={dict.disputes.columns.openedBy}
                value={disputeOpenerLabel(dispute)}
              />
              <DetailRow
                label={dict.disputes.columns.reason}
                value={disputeReasonLabel(dispute.reasonKey)}
              />
              <DetailRow
                label={dict.disputes.detail.heldForJob}
                value={
                  <MoneyText
                    amountMinor={dispute.heldAmount.amountMinor}
                    currency={dispute.heldAmount.currency}
                  />
                }
              />
              <DetailRow
                label={dict.audit.columns.time}
                value={formatDateTime(dispute.openedAt)}
              />
              {dispute.description ? (
                <DetailRow label={dict.disputes.detail.descriptionLabel} value={dispute.description} />
              ) : null}
              {dispute.slaDueAt ? (
                <DetailRow label={dict.disputes.detail.slaLabel} value={formatDateTime(dispute.slaDueAt)} />
              ) : null}
              {dispute.customerEvidenceDueAt ? (
                <DetailRow
                  label={dict.disputes.detail.customerWindowLabel}
                  value={formatDateTime(dispute.customerEvidenceDueAt)}
                />
              ) : null}
              {dispute.providerEvidenceDueAt ? (
                <DetailRow
                  label={dict.disputes.detail.providerWindowLabel}
                  value={formatDateTime(dispute.providerEvidenceDueAt)}
                />
              ) : null}
              {dispute.assignedToAdminId ? (
                <DetailRow
                  label={dict.support.columns.assigned}
                  value={dispute.assignedToAdminId}
                />
              ) : null}
            </div>
          </section>

          <EvidenceGallery dispute={dispute} />
          <ProofPhotos dispute={dispute} />
          <CaseFacts dispute={dispute} />
          <PartyHistory dispute={dispute} />
          {dispute.status === 'open' || dispute.status === 'in_review' ? (
            <RequestInfoForm dispute={dispute} />
          ) : null}

          <ResolutionSection dispute={dispute} />
        </>
      ) : null}
    </div>
  );
}
