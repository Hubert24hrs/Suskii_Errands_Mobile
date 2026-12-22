'use client';

import Link from 'next/link';
import { useRef, useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { offerRepository } from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { serverClockOffsetMs } from '@/lib/serverClock';
import { awaitsAnswerFrom, isOwnPending, type Offer, type OfferRequest, type OfferStatus } from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { Modal } from '@/components/Modal';
import { MoneyField } from '@/components/MoneyField';
import { MoneyText } from '@/components/MoneyText';
import { StatusChip } from '@/components/StatusChip';
import {
  Notice,
  btnDanger,
  btnPrimary,
  btnSecondary,
  card,
  errorText,
  fill,
  formatDateTime,
} from '../_shared';
import { OfferErrand, acceptedLine } from './OfferErrand';

function tone(status: OfferStatus, theirTurn: boolean) {
  if (theirTurn) return 'warning' as const;
  switch (status) {
    case 'accepted':
      return 'success' as const;
    case 'pending':
      return 'info' as const;
    default:
      return 'neutral' as const;
  }
}

/**
 * The current row of one of the provider's negotiation threads, with the
 * actions the server allows on it. Shared by My offers and the feed sheet so
 * the turn rule lives in one place.
 *
 * A counter is a new row (`Offer.authorSide`): when the customer counters,
 * the provider's row becomes `countered` history and the customer's row is
 * the pending one. So the provider answers a customer-written pending row
 * (accept, counter, decline, all on THAT row's id) and can only withdraw a
 * row they wrote. Pass current rows only (`currentOffers`).
 */
export function ProviderOfferCard({
  offer,
  dict,
  errand,
  jobHref,
  testId,
}: {
  offer: Offer;
  dict: Dictionary;
  /** What the offer is on, where the page does not say it already. */
  errand?: OfferRequest;
  /** Where an accepted offer goes on. */
  jobHref?: string;
  testId?: string;
}) {
  const t = dict.provider;
  const queryClient = useQueryClient();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  const [counterOpen, setCounterOpen] = useState(false);
  const [counterAmount, setCounterAmount] = useState<number | null>(null);
  // One key per intent, kept across retries of that intent.
  const keys = useRef<Record<string, string>>({});
  const keyFor = (intent: string) => (keys.current[intent] ??= newIdempotencyKey());

  async function act(intent: string, run: (key: string) => Promise<unknown>, done?: string) {
    setBusy(true);
    setNotice(undefined);
    try {
      await run(keyFor(intent));
      delete keys.current[intent];
      if (done) setNotice({ text: done, tone: 'success' });
      setCounterOpen(false);
      await queryClient.invalidateQueries({ queryKey: ['provider', 'offers'] });
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  const theirTurn = awaitsAnswerFrom(offer, 'provider');
  const mine = isOwnPending(offer, 'provider');
  const statusLabel = theirTurn
    ? t.offers.statuses.countered
    : ((t.offers.statuses as Record<string, string>)[offer.status] ?? offer.status);
  const accepted = offer.status === 'accepted';
  const next = accepted && errand ? acceptedLine(dict, errand.status) : undefined;
  return (
    <div className={`${card} flex flex-col gap-sm`} data-testid={testId ?? `my-offer-${offer.id}`}>
      {errand ? (
        <div className="border-b border-outline pb-md dark:border-outline-dark">
          <OfferErrand errand={errand} dict={dict} />
        </div>
      ) : null}
      <div className="flex flex-wrap items-center justify-between gap-sm">
        <MoneyText
          amountMinor={offer.amount.amountMinor}
          currency={offer.amount.currency}
          className="text-title-large text-ink-primary dark:text-ink-dark-primary"
        />
        <StatusChip label={statusLabel} tone={tone(offer.status, theirTurn)} />
      </div>
      {theirTurn ? (
        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary" data-testid={`offer-countered-${offer.id}`}>
          {t.offers.customerCountered}{' '}
          <MoneyText amountMinor={offer.amount.amountMinor} currency={offer.amount.currency} />.
        </p>
      ) : null}
      {offer.message ? <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{offer.message}</p> : null}
      <div className="flex flex-wrap gap-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        <span>{fill(t.offers.round, { round: offer.round })}</span>
        <span>{formatDateTime(offer.createdAt)}</span>
        {offer.status === 'pending' && offer.expiresAt ? (
          <span>
            {t.offers.expiresIn}{' '}
            <CountdownTimer
              deadline={offer.expiresAt.toISOString()}
              clockOffsetMs={serverClockOffsetMs()}
              expiredLabel={t.offers.statuses.expired}
            />
          </span>
        ) : null}
      </div>
      {theirTurn ? (
        <div className="flex flex-wrap gap-sm">
          <button
            type="button"
            data-testid={`offer-accept-${offer.id}`}
            disabled={busy}
            className={btnPrimary}
            onClick={() => void act('accept', (key) => offerRepository.acceptOffer(offer.id, key), t.offers.accepted)}
          >
            {t.offers.acceptCounter}
          </button>
          <button
            type="button"
            data-testid={`offer-counter-${offer.id}`}
            disabled={busy}
            className={btnSecondary}
            onClick={() => setCounterOpen(true)}
          >
            {t.offers.counter}
          </button>
          <button
            type="button"
            data-testid={`offer-decline-${offer.id}`}
            disabled={busy}
            className={btnDanger}
            onClick={() => void act('decline', (key) => offerRepository.declineOffer(offer.id, key))}
          >
            {t.offers.decline}
          </button>
        </div>
      ) : null}
      {mine ? (
        <div>
          <button
            type="button"
            data-testid={`offer-withdraw-${offer.id}`}
            disabled={busy}
            className={btnDanger}
            onClick={() => void act('withdraw', (key) => offerRepository.withdrawOffer(offer.id, key), t.offerSheet.withdrawn)}
          >
            {t.offerSheet.withdraw}
          </button>
        </div>
      ) : null}
      {next ? <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{next}</p> : null}
      {accepted && jobHref ? (
        <Link
          href={jobHref}
          data-testid={`offer-job-${offer.id}`}
          className="w-fit text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
        >
          {t.jobs.open}
        </Link>
      ) : null}
      <Notice text={next && notice?.tone === 'success' ? undefined : notice?.text} tone={notice?.tone} />
      <Modal open={counterOpen} onClose={() => setCounterOpen(false)} title={t.offers.counterTitle} closeLabel={dict.common.close}>
        <div className="flex flex-col gap-md">
          <MoneyField
            label={t.offers.counterAmount}
            currency={offer.amount.currency}
            valueMinor={counterAmount}
            onChange={setCounterAmount}
          />
          <button
            type="button"
            data-testid={`offer-counter-send-${offer.id}`}
            disabled={busy || counterAmount === null || counterAmount <= 0}
            className={btnPrimary}
            onClick={() =>
              void act(`counter:${counterAmount}`, (key) =>
                offerRepository.counterOffer({
                  offerId: offer.id,
                  amount: { amountMinor: counterAmount ?? 0, currency: offer.amount.currency },
                  idempotencyKey: key,
                }),
              )
            }
          >
            {t.offers.counterSend}
          </button>
        </div>
      </Modal>
    </div>
  );
}
