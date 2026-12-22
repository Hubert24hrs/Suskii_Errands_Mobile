'use client';

import { useEffect, useMemo, useRef, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { PLAY_LISTING } from '@/lib/appLinks';
import type { Dictionary } from '@/lib/i18n/en';
import { newIdempotencyKey } from '@/lib/idempotency';
import { serverClockOffsetMs } from '@/lib/serverClock';
import {
  catalogRepository,
  isAppError,
  offerRepository,
} from '@/lib/repositories';
import {
  awaitsAnswerFrom,
  currentOffers,
  isOwnPending,
  type JobRequest,
  type Offer,
  type RankedOffer,
} from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { Modal } from '@/components/Modal';
import { MoneyField } from '@/components/MoneyField';
import { MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText } from '../_shared';

function offerStatusLabel(dict: Dictionary, status: Offer['status']): string {
  const table = dict.offers.statuses as Record<string, string>;
  return table[status] ?? status;
}

/** Fills a `{count}` dict template, picking the singular form for 1. */
function countLabel(one: string, many: string, count: number): string {
  return (count === 1 ? one : many).replace('{count}', String(count));
}

function OfferCard({
  offer,
  rank,
  isTopMatch,
  dict,
  clockOffsetMs,
  maxRounds,
  onHold,
}: {
  offer: Offer;
  /** Server ranking row for this offer (undefined when the ranking has not
   * loaded or failed — the card renders fine without it). */
  rank?: RankedOffer;
  isTopMatch: boolean;
  dict: Dictionary;
  clockOffsetMs: number;
  maxRounds: number;
  /** Another provider's bid is picked: this one waits (ERR_PICK_ACTIVE). */
  onHold: boolean;
}) {
  // One idempotency key per offer-action intent; reused on retry, regenerated
  // after success or when the counter inputs change.
  const actionKeys = useRef<Record<string, string>>({});
  const keyFor = (action: string) =>
    (actionKeys.current[action] ??= newIdempotencyKey());

  const [counterOpen, setCounterOpen] = useState(false);
  const [counterAmountMinor, setCounterAmountMinor] = useState<number | null>(null);
  const [counterMessage, setCounterMessage] = useState('');
  const [actionError, setActionError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  // Only a pending row the provider wrote is the customer's to answer; the
  // customer's own counter waits on the provider (ERR_OFFER_NOT_YOUR_TURN).
  const actionable = awaitsAnswerFrom(offer, 'customer') && !onHold;
  const waiting = isOwnPending(offer, 'customer');
  const greyed =
    offer.status === 'expired' ||
    offer.status === 'withdrawn' ||
    offer.status === 'declined';
  const roundsLeft = offer.round < maxRounds;
  // Empty until the provider's card has loaded: no rating or trust level is known either.
  const known = offer.providerName !== '';

  const run = async (action: () => Promise<unknown>, keyName: string): Promise<boolean> => {
    setBusy(true);
    setActionError(null);
    try {
      await action();
      delete actionKeys.current[keyName];
      return true;
    } catch (error) {
      if (isAppError(error, 'ERR_OFFER_NOT_ACTIVE')) {
        setActionError(dict.offers.anotherProviderSelected);
      } else {
        setActionError(errorText(dict, error));
      }
      return false;
    } finally {
      setBusy(false);
    }
  };

  const submitCounter = async () => {
    if (counterAmountMinor === null || counterAmountMinor <= 0) return;
    const ok = await run(
      () =>
        offerRepository.counterOffer({
          offerId: offer.id,
          amount: { amountMinor: counterAmountMinor, currency: offer.amount.currency },
          message: counterMessage.trim() === '' ? undefined : counterMessage.trim(),
          idempotencyKey: keyFor(`counter:${counterAmountMinor}:${counterMessage}`),
        }),
      `counter:${counterAmountMinor}:${counterMessage}`,
    );
    if (ok) setCounterOpen(false);
  };

  return (
    <li
      className={`rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised ${
        greyed ? 'opacity-60' : ''
      }`}
    >
      <div className="flex flex-wrap items-center justify-between gap-md">
        <div>
          <p className="text-title-large text-ink-primary dark:text-ink-dark-primary">
            {known ? offer.providerName : dict.offers.unnamed}
          </p>
          {known || rank ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              ★ {rank ? rank.ratingAvg.toFixed(2) : offer.providerRating}
              {rank
                ? ` · ${countLabel(dict.offers.ratingCountLabelOne, dict.offers.ratingCountLabel, rank.ratingCount)}`
                : ''}
              {known ? ` · ${offer.providerTrustLevel}` : ''}
            </p>
          ) : null}
        </div>
        <StatusChip
          label={offerStatusLabel(dict, offer.status)}
          tone={
            offer.status === 'accepted'
              ? 'success'
              : offer.status === 'pending'
                ? 'info'
                : 'neutral'
          }
        />
      </div>

      {rank ? (
        <div className="mt-md flex flex-wrap items-center gap-sm">
          {isTopMatch ? (
            <StatusChip label={dict.offers.topMatch} tone="success" />
          ) : null}
          {rank.factors.cheapest ? (
            <StatusChip label={dict.offers.factorBestPrice} tone="info" />
          ) : null}
          {rank.factors.newProvider ? (
            <StatusChip label={dict.offers.factorNewProvider} tone="info" />
          ) : null}
          {rank.distanceKm !== undefined ? (
            <span
              data-testid={`offer-distance-${offer.id}`}
              className="text-body-small text-ink-primary dark:text-ink-dark-primary"
            >
              📍 {dict.offers.distanceKm.replace('{km}', rank.distanceKm.toFixed(1))}
            </span>
          ) : null}
          <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {countLabel(
              dict.offers.comparedAgainstOne,
              dict.offers.comparedAgainst,
              rank.factors.offersCompared,
            )}
          </span>
        </div>
      ) : null}

      <div className="mt-md flex flex-wrap items-baseline justify-between gap-md">
        <MoneyText
          amountMinor={offer.amount.amountMinor}
          currency={offer.amount.currency}
          className="text-headline-medium text-ink-primary dark:text-ink-dark-primary"
        />
        <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.offers.roundLabel} {offer.round}/{maxRounds}
        </span>
      </div>

      {offer.message ? (
        <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {offer.message}
        </p>
      ) : null}

      {onHold ? (
        <p
          data-testid={`offer-on-hold-${offer.id}`}
          className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary"
        >
          {dict.offers.onHold}
        </p>
      ) : null}

      {waiting ? (
        <p
          data-testid={`offer-waiting-${offer.id}`}
          className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary"
        >
          {dict.offers.waitingForProvider}
        </p>
      ) : null}

      {offer.expiresAt && offer.status === 'pending' ? (
        <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.offers.expiresInLabel}:{' '}
          <CountdownTimer
            deadline={offer.expiresAt.toISOString()}
            clockOffsetMs={clockOffsetMs}
            expiredLabel={dict.offers.expired}
          />
        </p>
      ) : null}

      {actionError ? (
        <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
          {actionError}
        </p>
      ) : null}

      {actionable ? (
        <div className="mt-lg flex flex-wrap gap-sm">
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              void run(
                () => offerRepository.acceptOffer(offer.id, keyFor('accept')),
                'accept',
              )
            }
            className="rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.offers.accept}
          </button>
          {roundsLeft ? (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                setActionError(null);
                setCounterOpen(true);
              }}
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {dict.offers.counter}
            </button>
          ) : null}
          <button
            type="button"
            disabled={busy}
            onClick={() =>
              void run(
                () => offerRepository.declineOffer(offer.id, keyFor('decline')),
                'decline',
              )
            }
            className="rounded-md px-lg py-sm text-label-large text-ink-secondary transition-colors duration-normal ease-standard hover:text-ink-primary disabled:opacity-50 dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary"
          >
            {dict.offers.decline}
          </button>
        </div>
      ) : null}

      <Modal
        open={counterOpen}
        onClose={() => setCounterOpen(false)}
        title={dict.offers.counterTitle}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <MoneyField
            label={dict.offers.counterAmountLabel}
            currency={offer.amount.currency}
            valueMinor={counterAmountMinor}
            onChange={setCounterAmountMinor}
          />
          <div className="flex flex-col gap-xs">
            <label
              htmlFor={`counter-message-${offer.id}`}
              className="text-label-large text-ink-primary dark:text-ink-dark-primary"
            >
              {dict.offers.counterMessageLabel}
            </label>
            <textarea
              id={`counter-message-${offer.id}`}
              rows={3}
              value={counterMessage}
              onChange={(e) => setCounterMessage(e.target.value)}
              className="rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
            />
          </div>
          <button
            type="button"
            disabled={busy || counterAmountMinor === null || counterAmountMinor <= 0}
            onClick={() => void submitCounter()}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.offers.counterSend}
          </button>
        </div>
      </Modal>
    </li>
  );
}

export function OffersBoard({ job, dict }: { job: JobRequest; dict: Dictionary }) {
  // Captured once — the offset is fixed for the session after bootstrap.
  const clockOffsetMs = useMemo(() => serverClockOffsetMs(), []);

  const [offers, setOffers] = useState<Offer[] | undefined>(undefined);
  useEffect(() => {
    // One card per negotiation: an answered (`countered`) row has a newer
    // row in its thread, which is the one to act on.
    const unsubscribe = offerRepository.watchOffers(job.id, (all) => setOffers(currentOffers(all)));
    return unsubscribe;
  }, [job.id]);

  // Countering a bid picks it; "Choose another bid" releases the pick
  // (release_pick). One key per intent, kept across retries.
  const pickedOffer = job.pickedThreadId
    ? offers?.find((o) => o.threadId === job.pickedThreadId)
    : undefined;
  const releaseKey = useRef<string | null>(null);
  const [releasing, setReleasing] = useState(false);
  const [releaseError, setReleaseError] = useState<string | null>(null);
  const chooseAnother = async () => {
    setReleasing(true);
    setReleaseError(null);
    try {
      releaseKey.current ??= newIdempotencyKey();
      await offerRepository.releasePick(job.id, releaseKey.current);
      releaseKey.current = null;
    } catch (error) {
      setReleaseError(errorText(dict, error));
    } finally {
      setReleasing(false);
    }
  };

  // Re-rank whenever the offers on the table change (new arrival, counter,
  // status flip). The RPC's row order IS the ranking — it is not a price
  // sort, and it is never re-sorted client-side.
  const offersVersion = useMemo(
    () =>
      (offers ?? [])
        .map((o) => `${o.id}:${o.status}:${o.round}:${o.amount.amountMinor}`)
        .join('|'),
    [offers],
  );
  const rankedQuery = useQuery({
    queryKey: ['offers', 'ranked', job.id, offersVersion],
    queryFn: () => offerRepository.getRankedOffers(job.id),
    enabled: (offers?.length ?? 0) > 0,
  });
  // Ranking is additive: while it loads or if it fails, the board falls
  // back to the watched list order with no badges.
  const ranked = rankedQuery.data;

  // Closest first by default (ADR-0022); "best match" is the server's score.
  // Closest first is a stable sort of the score order, so equally near offers
  // keep the server's ranking.
  const [closestFirst, setClosestFirst] = useState(true);

  const orderedOffers = useMemo(() => {
    if (offers === undefined || ranked === undefined || ranked.length === 0) {
      return offers;
    }
    const byId = new Map(offers.map((o) => [o.id, o]));
    const rankedIds = new Set<string>();
    const ordered: Offer[] = [];
    const byChoice = closestFirst
      ? [...ranked].sort(
          (a, b) => (a.distanceKm ?? Number.POSITIVE_INFINITY) - (b.distanceKm ?? Number.POSITIVE_INFINITY),
        )
      : ranked;
    for (const r of byChoice) {
      const offer = byId.get(r.offerId);
      if (offer !== undefined && !rankedIds.has(offer.id)) {
        rankedIds.add(offer.id);
        ordered.push(offer);
      }
    }
    // Offers the ranking does not cover (accepted/expired/declined) keep
    // their existing list order after the ranked live ones.
    for (const offer of offers) {
      if (!rankedIds.has(offer.id)) ordered.push(offer);
    }
    return ordered;
  }, [offers, ranked, closestFirst]);

  const rankByOfferId = useMemo(
    () => new Map((ranked ?? []).map((r) => [r.offerId, r])),
    [ranked],
  );
  const topOfferId = ranked?.[0]?.offerId;

  const categoriesQuery = useQuery({
    queryKey: ['catalog', 'categories'],
    queryFn: () => catalogRepository.getCategories(),
  });
  const category = categoriesQuery.data?.find((c) => c.id === job.categoryId);
  const maxRounds = category?.maxCounterRounds ?? 1;

  return (
    <section className="mt-xxl">
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
        {dict.offers.title}
      </h2>
      {/* Nothing reaches somebody who has only the website: no email, no text, no browser alert. */}
      <p
        data-testid="offers-stay"
        className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary"
      >
        {dict.offers.stayHere}{' '}
        <a
          href={PLAY_LISTING}
          rel="noopener noreferrer"
          className="inline-block py-sm text-brand-primary underline dark:text-brand-secondary"
        >
          {dict.offers.getApp}
        </a>
      </p>
      {ranked !== undefined && ranked.length > 0 ? (
        <>
          <div className="mt-md flex w-fit rounded-md border border-outline p-xs dark:border-outline-dark" role="tablist">
            {([true, false] as const).map((closest) => (
              <button
                key={String(closest)}
                type="button"
                role="tab"
                aria-selected={closestFirst === closest}
                data-testid={closest ? 'offers-sort-closest' : 'offers-sort-best'}
                onClick={() => setClosestFirst(closest)}
                className={`rounded-sm px-md py-xs text-label-large ${
                  closestFirst === closest
                    ? 'bg-brand-primary text-brand-on-primary'
                    : 'text-ink-secondary hover:text-ink-primary dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary'
                }`}
              >
                {closest ? dict.offers.sortClosest : dict.offers.sortBest}
              </button>
            ))}
          </div>
          <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {closestFirst ? dict.offers.closestNote : dict.offers.rankedNote}
          </p>
        </>
      ) : null}
      {pickedOffer ? (
        <div
          data-testid="offers-picked"
          className="mt-lg rounded-lg border border-outline p-lg dark:border-outline-dark"
        >
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.offers.pickedBanner.replace(
              '{name}',
              pickedOffer.providerName || dict.offers.unnamedInText,
            )}
          </p>
          {releaseError ? (
            <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
              {releaseError}
            </p>
          ) : null}
          <button
            type="button"
            data-testid="offers-choose-another"
            disabled={releasing}
            onClick={() => void chooseAnother()}
            className="mt-md rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {dict.offers.chooseAnother}
          </button>
        </div>
      ) : null}
      <div className="mt-lg">
        {orderedOffers === undefined ? (
          <StateBlock variant="loading" />
        ) : orderedOffers.length === 0 ? (
          <StateBlock
            variant="empty"
            emptyTitle={dict.offers.emptyTitle}
            emptyBody={dict.offers.emptyBody}
          />
        ) : (
          <ul className="flex flex-col gap-lg">
            {orderedOffers.map((offer) => (
              <OfferCard
                key={offer.id}
                offer={offer}
                rank={rankByOfferId.get(offer.id)}
                isTopMatch={offer.id === topOfferId}
                dict={dict}
                clockOffsetMs={clockOffsetMs}
                maxRounds={maxRounds}
                onHold={
                  job.pickedThreadId !== undefined &&
                  offer.threadId !== undefined &&
                  offer.threadId !== job.pickedThreadId &&
                  offer.status === 'pending'
                }
              />
            ))}
          </ul>
        )}
      </div>
    </section>
  );
}
