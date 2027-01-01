'use client';

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { PLAY_LISTING } from '@/lib/appLinks';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  bootstrapRepository,
  catalogRepository,
  providerRepository,
} from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { idActionLabel, idStageBody, idStageLabel } from '@/lib/idWords';
import { mapPlaceUrl } from '@/lib/mapLinks';
import { useIdGlance } from '@/lib/useIdGlance';
import {
  currentOffers,
  type JobRequest,
  type Offer,
  type PlaceRef,
  type ServiceCategory,
  type VerificationStatus,
} from '@/mocks/types';
import { MapLink } from '@/components/MapLink';
import { Modal } from '@/components/Modal';
import { MoneyField } from '@/components/MoneyField';
import { MoneyText, formatMoney } from '@/components/MoneyText';
import { RequestPhotos } from '@/components/RequestPhotos';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { DashboardHeader } from './DashboardHeader';
import { LocationNote } from './LocationNote';
import { ProviderOfferCard } from './offers/ProviderOfferCard';
import {
  ProviderPage,
  Notice,
  btnPrimary,
  btnSecondary,
  card,
  categoryLabel,
  errorText,
  fill,
  formatDateTime,
  inputClass,
  labelClass,
  mutedText,
  pageTitle,
  sectionTitle,
  urgencyLabel,
} from './_shared';

export function ProviderFeedClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider;
  const queryClient = useQueryClient();
  const [toggling, setToggling] = useState(false);
  const [toggleError, setToggleError] = useState<string>();
  const [nearby, setNearby] = useState<JobRequest[] | undefined>(undefined);
  const [selected, setSelected] = useState<JobRequest | undefined>(undefined);

  const summary = useQuery({ queryKey: ['provider', 'home'], queryFn: () => providerRepository.getHomeSummary() });
  const categories = useQuery({ queryKey: ['catalog', 'categories'], queryFn: () => catalogRepository.getCategories() });

  useEffect(() => providerRepository.watchNearbyRequests(setNearby), []);

  async function setOnline(online: boolean) {
    setToggling(true);
    setToggleError(undefined);
    try {
      await providerRepository.setOnline(online, newIdempotencyKey());
      await queryClient.invalidateQueries({ queryKey: ['provider', 'home'] });
    } catch (error) {
      setToggleError(errorText(dict, error));
    } finally {
      setToggling(false);
    }
  }

  const data = summary.data;
  // The server lists errands to an approved provider only; for anybody else this would load for ever.
  const mayLook = !data || data.verificationStatus === 'verified';

  return (
    <ProviderPage locale={locale} dict={dict}>
      <h1 className={pageTitle}>{t.feed.title}</h1>
      <DashboardHeader locale={locale} dict={dict} />

      {summary.isPending ? (
        <StateBlock variant="loading" />
      ) : summary.isLoadingError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, summary.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void summary.refetch()}
        />
      ) : data ? (
        <div className="flex flex-col gap-lg">
          {data.verificationStatus === 'verified' ? null : (
            <StandingCard status={data.verificationStatus} locale={locale} dict={dict} />
          )}
          <div className="grid gap-lg sm:grid-cols-2">
            <div className={`${card} flex flex-col gap-md`} data-testid="provider-online-card">
              <div className="flex items-center gap-sm">
                <span
                  aria-hidden
                  className={`inline-block h-3 w-3 rounded-pill ${data.online ? 'bg-success dark:bg-success-dark' : 'bg-outline dark:bg-outline-dark'}`}
                />
                <span className={sectionTitle} data-testid="provider-online-state">
                  {data.online ? t.feed.online : t.feed.offline}
                </span>
              </div>
              {data.verificationStatus === 'verified' ? <LocationNote online={data.online} dict={dict} /> : null}
              <button
                type="button"
                data-testid="provider-online-toggle"
                disabled={toggling}
                onClick={() => void setOnline(!data.online)}
                className={data.online ? btnSecondary : btnPrimary}
              >
                {data.online ? t.feed.goOffline : t.feed.goOnline}
              </button>
              <Notice text={toggleError} tone="error" />
            </div>
            <div className={`${card} flex flex-col gap-xs`}>
              <span className={mutedText}>{t.feed.todayEarnings}</span>
              <MoneyText
                amountMinor={data.todayEarnings.amountMinor}
                currency={data.todayEarnings.currency}
                className="text-headline-medium text-ink-primary dark:text-ink-dark-primary"
              />
              <span className={mutedText}>
                {data.completedToday} {t.feed.completedToday}
              </span>
            </div>
          </div>
          {data.documentWarnings.length > 0 ? (
            <section className="flex flex-col gap-sm">
              <h2 className={sectionTitle}>{t.feed.docWarnings}</h2>
              {data.documentWarnings.map((w) => (
                <div key={w.documentTypeKey} className={`${card} text-body-medium text-warning dark:text-warning-dark`}>
                  {fill(t.feed.docExpiry, {
                    document: (t.documents as Record<string, string>)[w.documentTypeKey] ?? w.documentTypeKey,
                    days: w.daysRemaining,
                  })}
                </div>
              ))}
            </section>
          ) : null}
        </div>
      ) : null}

      {mayLook ? (
        <section className="flex flex-col gap-md">
          <h2 className={sectionTitle}>{t.feed.nearby}</h2>
          {nearby === undefined ? (
            <StateBlock variant="loading" />
          ) : nearby.length === 0 ? (
            <div className="flex flex-col items-center text-center">
              <StateBlock variant="empty" emptyTitle={t.feed.nearbyEmpty} />
              {data?.verificationStatus === 'verified' ? (
                <p data-testid="feed-alerts" className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                  {t.feed.nearbyAlerts}{' '}
                  <a
                    href={PLAY_LISTING}
                    rel="noopener noreferrer"
                    className="inline-block py-sm text-brand-primary underline dark:text-brand-secondary"
                  >
                    {dict.offers.getApp}
                  </a>
                </p>
              ) : null}
            </div>
          ) : (
            <ul className="flex flex-col gap-md" data-testid="provider-feed">
              {nearby.map((request) => (
                <li
                  key={request.id}
                  className={`${card} relative flex flex-col gap-sm transition-colors hover:border-brand-primary dark:hover:border-brand-secondary`}
                >
                  {/* All of the card opens the errand; the link to the map lies over it. */}
                  <button
                    type="button"
                    data-testid={`feed-${request.id}`}
                    onClick={() => setSelected(request)}
                    className="w-full text-left after:absolute after:inset-0"
                  >
                    <div className="flex flex-wrap items-center justify-between gap-sm">
                      <span className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
                        {categoryLabel(dict, categories.data ?? [], request.categoryId)}
                      </span>
                      <StatusChip label={urgencyLabel(dict, request.urgency)} tone={request.urgency === 'standard' ? 'neutral' : 'warning'} />
                    </div>
                    <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">{request.description}</p>
                    <div className="mt-sm flex flex-wrap gap-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                      {request.pickup.label ? <span>{request.pickup.label}</span> : null}
                      {request.destination ? <span>{t.feed.hasDestination}</span> : null}
                      {request.scheduledAt ? (
                        <span>{fill(t.feed.scheduledFor, { when: formatDateTime(request.scheduledAt) })}</span>
                      ) : null}
                      {request.preferredPrice ? (
                        <span>
                          {t.feed.budget}:{' '}
                          <MoneyText amountMinor={request.preferredPrice.amountMinor} currency={request.preferredPrice.currency} />
                        </span>
                      ) : null}
                      <span>
                        {t.feed.posted} {formatDateTime(request.createdAt)}
                      </span>
                    </div>
                  </button>
                  {request.pickup.point ? (
                    <MapLink href={mapPlaceUrl(request.pickup.point)} label={t.feed.seeArea} className="relative" />
                  ) : null}
                </li>
              ))}
            </ul>
          )}
        </section>
      ) : null}

      {selected ? (
        <FeedRequestModal
          request={selected}
          categories={categories.data ?? []}
          dict={dict}
          onClose={() => setSelected(undefined)}
        />
      ) : null}
    </ProviderPage>
  );
}

/** What somebody who is not approved yet still has to do. It goes by the ID itself where the country
 * asks for one: the standing `pending` means that something was sent and something is missing, and
 * somebody without a photo would read that they are being reviewed. */
function StandingCard({
  status,
  locale,
  dict,
}: {
  status: VerificationStatus;
  locale: Locale;
  dict: Dictionary;
}) {
  const t = dict.provider;
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const { id, reading } = useIdGlance(bootstrap.data?.countryPack, true);
  const stage = id?.stage === 'verified' ? undefined : id?.stage;
  const begun = id !== undefined && stage !== undefined && stage !== 'notStarted';
  const action = stage !== undefined ? idActionLabel(dict, stage) : status === 'in_review' ? undefined : t.nav.verification;
  if (reading) return null;
  return (
    <div data-testid="provider-standing" className={`${card} flex flex-wrap items-center justify-between gap-md`}>
      <div className="flex min-w-0 flex-col gap-xs">
        {begun ? <p className={sectionTitle}>{idStageLabel(dict, stage)}</p> : null}
        <p className="whitespace-pre-line text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {begun
            ? idStageBody(dict, id)
            : stage === undefined && status === 'in_review'
              ? t.feed.verificationPending
              : t.feed.verificationNeeded}
        </p>
      </div>
      {action !== undefined ? (
        <Link href={`/${locale}/provider/verification`} className={btnPrimary}>
          {action}
        </Link>
      ) : null}
    </div>
  );
}

/** One end of the errand as far as the server tells before the payment: about where it is, and
 * seldom a name. */
function FeedPlace({ name, place, dict }: { name: string; place: PlaceRef; dict: Dictionary }) {
  return (
    <>
      <dt className={mutedText}>{name}</dt>
      <dd className="flex flex-col text-ink-primary dark:text-ink-dark-primary">
        {place.label ? <span>{place.label}</span> : null}
        {place.point ? (
          <MapLink href={mapPlaceUrl(place.point)} label={dict.provider.feed.seeArea} place={name} />
        ) : null}
      </dd>
    </>
  );
}

function FeedRequestModal({
  request,
  categories,
  dict,
  onClose,
}: {
  request: JobRequest;
  categories: ServiceCategory[];
  dict: Dictionary;
  onClose: () => void;
}) {
  const t = dict.provider;
  const { pickup, destination, itemFloat } = request;
  const queryClient = useQueryClient();
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  // Read again while the window is open: the customer answers meanwhile.
  const myOffers = useQuery({
    queryKey: ['provider', 'offers'],
    queryFn: () => providerRepository.getMyOffers(),
    refetchInterval: 15_000,
  });
  const currency = request.currency ?? bootstrap.data?.countryPack.currencyCode;
  const [amount, setAmount] = useState<number | null>(request.preferredPrice?.amountMinor ?? null);
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  // One key per offer: a retry after a failure must replay, not create a second one, and another
  // price or message is another offer, which the server refuses under the key of the last.
  const offerKey = useRef<{ forInput: string; key: string }>(undefined);

  // The live row of this thread, whoever wrote it: the provider's own offer
  // waiting on the customer, the customer's counter waiting on them, or the
  // one that was accepted. Answered (`countered`) rows are history.
  const mine: Offer | undefined = currentOffers(myOffers.data ?? [])
    .filter((o) => o.requestId === request.id && (o.status === 'pending' || o.status === 'accepted'))
    .sort((a, b) => b.round - a.round)[0];

  async function send() {
    if (amount === null || amount <= 0 || currency === undefined) return;
    setBusy(true);
    setNotice(undefined);
    const note = message.trim() || undefined;
    const forInput = JSON.stringify([amount, currency, note]);
    if (offerKey.current?.forInput !== forInput) offerKey.current = { forInput, key: newIdempotencyKey() };
    try {
      await providerRepository.submitOffer({
        requestId: request.id,
        amount: { amountMinor: amount, currency },
        idempotencyKey: offerKey.current.key,
        message: note,
      });
      offerKey.current = undefined;
      setNotice({ text: t.offerSheet.sent, tone: 'success' });
      await queryClient.invalidateQueries({ queryKey: ['provider', 'offers'] });
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal open onClose={onClose} title={categoryLabel(dict, categories, request.categoryId)} closeLabel={dict.common.close}>
      <div className="flex flex-col gap-md" data-testid="feed-request-modal">
        <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">{request.description}</p>
        <dl className="grid grid-cols-[auto_1fr] gap-x-lg gap-y-xs text-body-medium">
          {pickup.label || pickup.point ? (
            <FeedPlace name={dict.requests.detail.pickup} place={pickup} dict={dict} />
          ) : null}
          {destination?.label || destination?.point ? (
            <FeedPlace name={dict.requests.detail.destination} place={destination} dict={dict} />
          ) : destination ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.destination}</dt>
              <dd className="text-ink-primary dark:text-ink-dark-primary">{t.feed.hasDestination}</dd>
            </>
          ) : null}
          <dt className={mutedText}>{dict.requests.detail.urgency}</dt>
          <dd className="text-ink-primary dark:text-ink-dark-primary">{urgencyLabel(dict, request.urgency)}</dd>
          {request.scheduledAt ? (
            <>
              <dt className={mutedText}>{dict.requests.detail.schedule}</dt>
              <dd className="text-ink-primary dark:text-ink-dark-primary">{formatDateTime(request.scheduledAt)}</dd>
            </>
          ) : null}
          {request.preferredPrice ? (
            <>
              <dt className={mutedText}>{t.feed.budget}</dt>
              <dd>
                <MoneyText amountMinor={request.preferredPrice.amountMinor} currency={request.preferredPrice.currency} />
              </dd>
            </>
          ) : null}
        </dl>
        {pickup.point ? <p className={mutedText}>{t.feed.areaNote}</p> : null}
        {itemFloat && itemFloat.amountMinor > 0 ? (
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {fill(t.feed.goodsMoney, { amount: formatMoney(itemFloat.amountMinor, itemFloat.currency) })}
          </p>
        ) : null}
        <RequestPhotos paths={request.mediaPaths} dict={dict} />

        {mine ? (
          <div className="flex flex-col gap-xs">
            <span className={labelClass}>{t.offerSheet.yourOffer}</span>
            <ProviderOfferCard offer={mine} dict={dict} testId="feed-my-offer" />
          </div>
        ) : currency === undefined ? null : (
          <div className="flex flex-col gap-md">
            <h3 className={sectionTitle}>{t.offerSheet.title}</h3>
            <MoneyField label={t.offerSheet.amount} currency={currency} valueMinor={amount} onChange={setAmount} />
            <label className="flex flex-col gap-xs">
              <span className={labelClass}>{t.offerSheet.message}</span>
              <textarea
                data-testid="offer-message"
                value={message}
                onChange={(e) => setMessage(e.target.value)}
                maxLength={280}
                rows={2}
                className={inputClass}
              />
            </label>
            <button
              type="button"
              data-testid="offer-send"
              disabled={busy || amount === null || amount <= 0}
              onClick={() => void send()}
              className={btnPrimary}
            >
              {t.offerSheet.send}
            </button>
          </div>
        )}
        <Notice text={notice?.text} tone={notice?.tone} />
      </div>
    </Modal>
  );
}
