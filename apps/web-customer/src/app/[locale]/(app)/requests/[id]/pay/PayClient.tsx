'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { httpsCheckoutUrl } from '@/lib/checkoutUrl';
import { featureOn } from '@/lib/featureSwitches';
import { newIdempotencyKey } from '@/lib/idempotency';
import { formatBpsPercent } from '@/lib/money';
import { rememberPayReturn } from '@/lib/payReturn';
import { serverClockOffsetMs } from '@/lib/serverClock';
import {
  bootstrapRepository,
  isAppError,
  paymentRepository,
  requestRepository,
} from '@/lib/repositories';
import { paymentMethodsFor } from '@/mocks/types';
import type {
  CustomerCharge,
  FloatTopUp,
  FloatTopUpStatus,
  JobRequest,
  JobStatus,
  Money,
  Payment,
  PaymentMethod,
  PaymentSession,
} from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { MoneyText, formatMoney } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { errorText, customerStatusLabel, statusTone } from '../../_shared';

/** initializePayment is only valid in these states (first attempt / TTL retry). */
const PAYABLE: ReadonlySet<JobStatus> = new Set(['agreed', 'payment_pending']);

/** A goods top-up with a payment behind it: to pay, paid, or lapsed unpaid. */
const TOP_UP_SHOWN: ReadonlySet<FloatTopUpStatus> = new Set(['approved', 'paid', 'expired']);

/** Why a payment failed when its window closed, as private.expire_payments writes it. */
const WINDOW_CLOSED = 'payment_ttl_expired';
// The money arrived when the provider may not work any more: the server sends it back whole.
const PROVIDER_GONE = 'provider_unavailable';

// The price and the payment of an agreed errand are refused with this code for one reason only.
const payErrorText = (dict: Dictionary, error: unknown) =>
  isAppError(error, 'ERR_OFFER_NOT_ACTIVE') ? dict.payment.providerGone : errorText(dict, error);

/** Baseline fetch (resolves unknown ids) + live updates via watchJob. */
function useJob(jobId: string) {
  const query = useQuery({
    queryKey: ['requests', 'mine'],
    queryFn: async () => {
      const [active, history] = await Promise.all([
        requestRepository.getMyActiveJobs(),
        requestRepository.getMyRequestHistory({ limit: 50 }),
      ]);
      return [...active, ...history];
    },
  });
  const [live, setLive] = useState<JobRequest | undefined>(undefined);
  useEffect(() => requestRepository.watchJob(jobId, setLive), [jobId]);
  return { query, job: live ?? query.data?.find((r) => r.id === jobId) };
}

/** The country's methods, in the pack's order. Every one finishes on the
 * gateway's hosted page; mobile money names its networks underneath. */
function MethodPicker({
  dict,
  methods,
  networks,
  method,
  onChange,
}: {
  dict: Dictionary;
  methods: readonly PaymentMethod[];
  networks: readonly string[];
  method: PaymentMethod | undefined;
  onChange: (method: PaymentMethod) => void;
}) {
  return (
    <fieldset>
      <legend className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
        {dict.payment.methodTitle}
      </legend>
      <div className="mt-sm grid grid-cols-2 gap-md">
        {methods.map((m) => (
          <label
            key={m}
            data-testid={`pay-method-${m}`}
            className={`flex cursor-pointer items-center gap-sm rounded-md border px-lg py-md text-body-large transition-colors duration-normal ease-standard ${
              method === m
                ? 'border-brand-primary bg-brand-primary/10 text-ink-primary dark:border-brand-secondary dark:text-ink-dark-primary'
                : 'border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
            }`}
          >
            <input
              type="radio"
              name="payment-method"
              value={m}
              checked={method === m}
              onChange={() => onChange(m)}
              className="accent-brand-primary"
            />
            <span className="flex min-w-0 flex-col">
              <span>{dict.payment.methods[m]}</span>
              {m === 'mobile_money' && networks.length > 0 ? (
                <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {networks.join(', ')}
                </span>
              ) : null}
            </span>
          </label>
        ))}
      </div>
    </fieldset>
  );
}

function ChargeLine({
  label,
  money,
  negative = false,
  total = false,
  testId,
}: {
  label: string;
  money: Money;
  negative?: boolean;
  total?: boolean;
  testId: string;
}) {
  return (
    <div
      data-testid={testId}
      className={`flex flex-wrap items-center justify-between gap-md ${
        total ? 'border-t border-outline pt-sm dark:border-outline-dark' : ''
      }`}
    >
      <dt
        className={
          total
            ? 'text-title-medium text-ink-primary dark:text-ink-dark-primary'
            : 'text-body-medium text-ink-secondary dark:text-ink-dark-secondary'
        }
      >
        {label}
      </dt>
      <dd>
        <MoneyText
          amountMinor={negative ? -money.amountMinor : money.amountMinor}
          currency={money.currency}
          className={
            total
              ? 'text-title-large text-ink-primary dark:text-ink-dark-primary'
              : 'text-body-large text-ink-primary dark:text-ink-dark-primary'
          }
        />
      </dd>
    </div>
  );
}

/**
 * The customer's lines exactly as the server sent them: the quote before a
 * payment exists, the payment's own snapshot after. Nothing is added up
 * here. The rate comes from the server too, never from the copy.
 */
function ChargeBreakdown({ dict, charge }: { dict: Dictionary; charge: CustomerCharge }) {
  const t = dict.payment;
  const bps = charge.serviceChargeBps;
  const showServiceCharge = charge.serviceCharge.amountMinor > 0 || (bps ?? 0) > 0;
  return (
    <dl className="flex flex-col gap-sm" data-testid="pay-breakdown">
      <ChargeLine label={t.servicePriceLabel} money={charge.price} testId="pay-line-price" />
      {charge.discount.amountMinor > 0 ? (
        <ChargeLine
          label={t.promoDiscountLabel}
          money={charge.discount}
          negative
          testId="pay-line-discount"
        />
      ) : null}
      {charge.goodsMoney.amountMinor > 0 ? (
        <ChargeLine label={t.goodsMoneyLabel} money={charge.goodsMoney} testId="pay-line-goods" />
      ) : null}
      {charge.goodsMoneyFee.amountMinor > 0 ? (
        <ChargeLine
          label={t.goodsMoneyFeeLabel}
          money={charge.goodsMoneyFee}
          testId="pay-line-goods-fee"
        />
      ) : null}
      {showServiceCharge ? (
        <ChargeLine
          label={
            bps === undefined
              ? t.serviceChargeLabel
              : t.serviceChargeRateLabel.replace('{percent}', formatBpsPercent(bps))
          }
          money={charge.serviceCharge}
          testId="pay-line-service-charge"
        />
      ) : null}
      <ChargeLine label={t.totalLabel} money={charge.total} total testId="pay-line-total" />
    </dl>
  );
}

/** A payment's own lines; a row without them still says what was charged. */
function PaymentCharge({ dict, payment }: { dict: Dictionary; payment: Payment }) {
  if (payment.charge) return <ChargeBreakdown dict={dict} charge={payment.charge} />;
  return (
    <dl data-testid="pay-breakdown">
      <ChargeLine label={dict.payment.totalLabel} money={payment.amount} total testId="pay-line-total" />
    </dl>
  );
}

/**
 * A transfer sent near the end of the window can arrive after it, and a card can be declined while a
 * transfer from the same page is on its way, so the bank may say paid while this page does not.
 * Somebody in that position must not pay a second time.
 */
function MoneyLeft({ dict, locale, text }: { dict: Dictionary; locale: Locale; text: string }) {
  return (
    <p className="mt-sm text-body-medium font-semibold text-ink-primary dark:text-ink-dark-primary">
      {text}{' '}
      <Link
        href={`/${locale}/support`}
        className="inline-block py-md text-brand-primary underline dark:text-brand-secondary"
      >
        {dict.payment.contactSupport}
      </Link>
    </p>
  );
}

/**
 * The extra goods money the customer approved (money-flows 3d): its own payment, created by
 * respond_float_top_up and finished on the same gateway page as the job's, long after the job
 * was paid. Every figure is the payment's own; nothing is added up here. A top-up that lapses
 * unpaid cannot be tried again: the provider is reimbursed the float and may dispute the rest.
 */
function FloatTopUpPayment({
  dict,
  locale,
  job,
  topUp,
  paymentId,
  header,
  backHref,
}: {
  dict: Dictionary;
  locale: Locale;
  job: JobRequest;
  topUp: FloatTopUp;
  paymentId: string;
  header: React.ReactNode;
  backHref: string;
}) {
  const t = dict.payment.topUp;
  const payment = topUp.payment;
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [underReview, setUnderReview] = useState(false);

  const paid = topUp.status === 'paid' || payment?.status === 'held';
  const lapsed = !paid && (topUp.status === 'expired' || payment?.status === 'failed');
  const waiting = !paid && !lapsed;

  // Back from the gateway's page, ask the server to check now rather than wait for the webhook,
  // as the job payment does. The job watch carries the authoritative status.
  const verifying = useRef(false);
  const verify = useCallback(async () => {
    if (verifying.current) return;
    verifying.current = true;
    try {
      const result = await paymentRepository.verifyPayment(paymentId);
      if (result.underReview) setUnderReview(true);
    } catch {
      // The watch is the source of truth; nothing to tell the customer.
    } finally {
      verifying.current = false;
    }
  }, [paymentId]);
  useEffect(() => {
    if (!waiting) return;
    void verify();
    const onVisible = () => {
      if (document.visibilityState === 'visible') void verify();
    };
    window.addEventListener('focus', onVisible);
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.removeEventListener('focus', onVisible);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [waiting, verify]);

  const openCheckout = async () => {
    setBusy(true);
    setError(null);
    try {
      const url = httpsCheckoutUrl(await paymentRepository.getCheckoutUrl({ paymentId, jobId: job.id }));
      if (url) {
        rememberPayReturn({ paymentId, jobId: job.id });
        window.location.assign(url);
      } else {
        setError(dict.payment.checkoutOpenFailed);
      }
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  const lines = (
    <dl className="flex flex-col gap-sm" data-testid="pay-topup-breakdown">
      <ChargeLine label={t.extraLabel} money={topUp.amount} testId="pay-topup-line-extra" />
      {payment && payment.fee.amountMinor > 0 ? (
        <ChargeLine label={dict.payment.goodsMoneyFeeLabel} money={payment.fee} testId="pay-topup-line-fee" />
      ) : null}
      <ChargeLine
        label={dict.payment.totalLabel}
        money={payment?.total ?? topUp.amount}
        total
        testId="pay-topup-line-total"
      />
    </dl>
  );
  const back = (
    <Link
      href={backHref}
      className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
    >
      {t.backToRequest}
    </Link>
  );

  if (paid) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        {header}
        <section
          data-testid="pay-topup-paid"
          className="mt-xxl rounded-lg border border-success bg-success/10 p-xl text-center dark:border-success-dark dark:bg-success-dark/20"
        >
          <h2 className="text-title-large text-success dark:text-success-dark">{t.paidTitle}</h2>
          <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">{t.paidBody}</p>
          <div className="mx-auto mt-lg max-w-md text-left">{lines}</div>
          <div className="mt-lg">{back}</div>
        </section>
      </div>
    );
  }

  if (lapsed) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        {header}
        <section
          data-testid="pay-topup-lapsed"
          className="mt-xxl rounded-lg border border-error bg-error/10 p-xl dark:border-error-dark dark:bg-error-dark/20"
        >
          <h2 className="text-title-large text-error dark:text-error-dark">{t.lapsedTitle}</h2>
          <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">{t.lapsedBody}</p>
          <MoneyLeft dict={dict} locale={locale} text={t.lapsedMoneyLeft} />
          <div className="mt-lg">{back}</div>
        </section>
      </div>
    );
  }

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      {header}
      <section
        data-testid="pay-topup"
        className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
      >
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.title}</h2>
        <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {t.body
            .replace('{spent}', formatMoney(topUp.spent.amountMinor, topUp.spent.currency))
            .replace('{amount}', formatMoney(topUp.amount.amountMinor, topUp.amount.currency))}
        </p>
        <div className="mt-lg">{lines}</div>
        <p className="mt-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">{t.heldNote}</p>
        {underReview ? (
          <p className="mt-md text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.payment.underReviewBody}
          </p>
        ) : (
          <>
            {payment?.expiresAt ? (
              <p className="mt-md text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                <CountdownTimer
                  deadline={payment.expiresAt.toISOString()}
                  clockOffsetMs={serverClockOffsetMs()}
                  label={dict.payment.ttlLabel}
                  expiredLabel={t.lapsedTitle}
                  className="font-semibold text-warning dark:text-warning-dark"
                />
              </p>
            ) : null}
            <button
              type="button"
              disabled={busy}
              onClick={() => void openCheckout()}
              data-testid="pay-topup-open-checkout"
              className="mt-lg w-full rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
            >
              {busy ? dict.common.loading : dict.payment.openCheckout}
            </button>
            <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.payment.checkoutLinkHint}
            </p>
          </>
        )}
        {error ? (
          <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
      </section>
      <div className="mt-lg">{back}</div>
    </div>
  );
}

export function PayClient({
  locale,
  jobId,
  dict,
}: {
  locale: Locale;
  jobId: string;
  dict: Dictionary;
}) {
  const { query, job } = useJob(jobId);
  const queryClient = useQueryClient();

  const [payment, setPayment] = useState<Payment | undefined>(undefined);
  useEffect(() => paymentRepository.watchPaymentForJob(jobId, setPayment), [jobId]);

  // How this country's customers pay, in the pack's order (Nigeria never
  // lists mobile money). No pack list, or no pack at all, means card.
  const bootstrap = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });
  const pack = bootstrap.data?.countryPack;
  const methods = bootstrap.isPending ? undefined : paymentMethodsFor(pack);
  const networks = pack?.mobileMoneyNetworks ?? [];

  // One idempotency key per payment intent (M3.14): a retried tap replays the
  // same initialization instead of creating a second payment. A new method or
  // promo is a new intent, and so is trying again after a failed attempt.
  const [picked, setPicked] = useState<PaymentMethod | undefined>(undefined);
  const method = picked !== undefined && methods?.includes(picked) ? picked : methods?.[0];
  const [payKey, setPayKey] = useState(() => newIdempotencyKey());
  const [session, setSession] = useState<PaymentSession | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [verificationRequired, setVerificationRequired] = useState(false);

  // The server took the money but finance is reviewing it (a short or wrong
  // currency capture). Nothing for the customer to redo.
  const [underReview, setUnderReview] = useState(false);

  // A failed attempt is over: trying again is a new payment, so a new key
  // (the old one would replay the failed attempt) and no old checkout page.
  const lastStatus = useRef<Payment['status'] | undefined>(undefined);
  useEffect(() => {
    const status = payment?.status;
    if (status === 'failed' && lastStatus.current !== 'failed') {
      setPayKey(newIdempotencyKey());
      setSession(undefined);
      setUnderReview(false);
    }
    lastStatus.current = status;
  }, [payment?.status]);

  // Coming back from the gateway's page is the moment to ask the server to
  // check (`payments-client` verify) rather than waiting for the webhook:
  // on arrival, and whenever the tab regains focus. Throttled server-side;
  // the watch carries the authoritative status, so a failure here is silent.
  const verifying = useRef(false);
  const verify = useCallback(async () => {
    if (verifying.current || !payment || payment.status !== 'pending') return;
    verifying.current = true;
    try {
      const result = await paymentRepository.verifyPayment(payment.id);
      // Only ever raised: an answer from inside the server's throttle window
      // leaves the flag out, and the failed-status effect above clears it.
      if (result.underReview) setUnderReview(true);
    } catch {
      // The watch is the source of truth; nothing to tell the customer.
    } finally {
      verifying.current = false;
    }
  }, [payment]);
  const pendingId = payment?.status === 'pending' ? payment.id : undefined;
  useEffect(() => {
    if (pendingId === undefined) return;
    void verify();
    const onVisible = () => {
      if (document.visibilityState === 'visible') void verify();
    };
    window.addEventListener('focus', onVisible);
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.removeEventListener('focus', onVisible);
      document.removeEventListener('visibilitychange', onVisible);
    };
    // Once per pending attempt; `verify` reads the latest payment itself.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pendingId]);

  /** The gateway's hosted page, in this tab: its redirect brings the
   * customer back to /pay/return, which returns here. */
  const openCheckout = (paymentId: string, url: string) => {
    const checkout = httpsCheckoutUrl(url);
    if (!checkout) {
      setError(dict.payment.checkoutOpenFailed);
      return;
    }
    rememberPayReturn({ paymentId, jobId });
    window.location.assign(checkout);
  };
  const checkoutLink = httpsCheckoutUrl(session?.checkoutUrl);

  /** The hosted page again: from this attempt if it had one, else asked for
   * (after a reload, or when the first answer came back without one). */
  const resumeCheckout = async (current: Payment) => {
    setBusy(true);
    setError(null);
    try {
      const url =
        session?.checkoutUrl ??
        (await paymentRepository.getCheckoutUrl({ paymentId: current.id, jobId }));
      if (url) {
        openCheckout(current.id, url);
      } else {
        setError(dict.payment.checkoutOpenFailed);
      }
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  // A promo code the server accepted. What it takes off is on the quote.
  const [promoInput, setPromoInput] = useState('');
  const [promoCode, setPromoCode] = useState<string | null>(null);
  // The code box follows the `promos` switch, and so does the code that is quoted and paid
  // with. The bootstrap is asked again when the tab regains focus, so the switch can go off
  // under a code already applied: its row and Remove are then gone, and it must not be sent.
  const promosOn = featureOn(bootstrap.data, 'promos');
  const activeCode = promosOn ? promoCode : null;
  // The switch taking an applied code away, or giving it back, changes the charge as Apply and
  // Remove do, and a different charge is a different intent.
  const promosWereOn = useRef(promosOn);
  useEffect(() => {
    if (promosWereOn.current === promosOn) return;
    promosWereOn.current = promosOn;
    if (promoCode !== null) setPayKey(newIdempotencyKey());
  }, [promosOn, promoCode]);

  // What paying would charge, line by line, as the server works it out: asked
  // while no payment is open, and asked again whenever the promo changes.
  const quoteKey = (code: string | null) => ['payments', 'quote', jobId, code] as const;
  const fetchQuote = (code: string | null) =>
    paymentRepository.getPaymentQuote({ jobId, promoCode: code ?? undefined });
  const quoteWanted =
    job !== undefined &&
    PAYABLE.has(job.status) &&
    (payment === undefined || payment.status === 'failed');
  const quote = useQuery({
    queryKey: quoteKey(activeCode),
    queryFn: () => fetchQuote(activeCode),
    enabled: quoteWanted,
    retry: false,
  });

  const applyPromo = async () => {
    const code = promoInput.trim();
    if (!code) return;
    setBusy(true);
    setError(null);
    try {
      // The quote checks the code exactly as paying will.
      await queryClient.fetchQuery({ queryKey: quoteKey(code), queryFn: () => fetchQuote(code) });
      setPromoCode(code);
      // A different charge is a different intent.
      setPayKey(newIdempotencyKey());
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  const removePromo = () => {
    setPromoCode(null);
    setPromoInput('');
    setPayKey(newIdempotencyKey());
  };

  const pickMethod = (m: PaymentMethod) => {
    if (m !== method) {
      setPicked(m);
      setPayKey(newIdempotencyKey());
    }
  };

  const pay = async () => {
    if (method === undefined) return;
    setBusy(true);
    setError(null);
    try {
      const result = await paymentRepository.initializePayment({
        jobId,
        method,
        idempotencyKey: payKey,
        promoCode: activeCode ?? undefined,
      });
      setSession(result);
      // Card and mobile money complete on the gateway's hosted page; open it
      // straight away rather than making the customer find it (audit Y.7).
      if (result.checkoutUrl) openCheckout(result.payment.id, result.checkoutUrl);
    } catch (e) {
      if (isAppError(e, 'ERR_VERIFICATION_REQUIRED')) {
        setVerificationRequired(true);
      } else {
        setError(payErrorText(dict, e));
      }
    } finally {
      setBusy(false);
    }
  };

  if (query.isPending && job === undefined) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (query.isError && job === undefined) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
        />
      </div>
    );
  }
  if (!job) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="empty"
          emptyTitle={dict.notFound.title}
          emptyBody={dict.notFound.body}
        />
        <div className="flex justify-center">
          <Link
            href={`/${locale}/requests`}
            className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
          >
            {dict.common.back}
          </Link>
        </div>
      </div>
    );
  }

  const backLink = (
    <Link
      href={`/${locale}/requests/${job.id}`}
      className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
    >
      {dict.common.back}
    </Link>
  );

  const header = (
    <div className="flex flex-wrap items-center justify-between gap-md">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.payment.title}
      </h1>
      <StatusChip label={customerStatusLabel(dict, job.status)} tone={statusTone(job.status)} />
    </div>
  );

  // --- A goods top-up the customer approved: its own payment, after the job's. ---
  const topUp = job.floatTopUp;
  if (!PAYABLE.has(job.status) && topUp?.paymentId && TOP_UP_SHOWN.has(topUp.status)) {
    return (
      <FloatTopUpPayment
        dict={dict}
        locale={locale}
        job={job}
        topUp={topUp}
        paymentId={topUp.paymentId}
        header={header}
        backHref={`/${locale}/requests/${job.id}`}
      />
    );
  }

  // --- Success: webhook flipped payment HELD and the job to PAID_HELD. ---
  if (payment?.status === 'held' || job.status === 'paid_held') {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        {header}
        <section className="mt-xxl rounded-lg border border-success bg-success/10 p-xl text-center dark:border-success-dark dark:bg-success-dark/20">
          <h2 className="text-title-large text-success dark:text-success-dark">
            {dict.payment.successTitle}
          </h2>
          <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">
            {dict.payment.successBody}
          </p>
          {payment && payment.status !== 'failed' ? (
            <div className="mx-auto mt-lg max-w-md text-left">
              <PaymentCharge dict={dict} payment={payment} />
            </div>
          ) : null}
          <p className="mt-md text-body-small text-ink-secondary dark:text-ink-dark-secondary">
            {dict.payment.heldNote}
          </p>
          <div className="mt-lg">{backLink}</div>
        </section>
      </div>
    );
  }

  // --- Pending: on the gateway's page, or waiting for its confirmation within the TTL. ---
  if (payment?.status === 'pending') {
    const reference = session?.reference ?? payment.gatewayReference;
    // Whether the gateway's page offers another way to pay beside the chosen one (`checkoutOptions`,
    // supabase/functions/_shared/payments/routing.ts). After a card nothing is promised: its page
    // never leads to a bank transfer, and in Rwanda it offers no other way at all.
    const otherWaysOnCheckout = (methods?.length ?? 0) > 1 && payment.method !== 'card';
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        {header}
        <section className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl text-center dark:border-outline-dark dark:bg-surface-dark-raised">
          <div className="mx-auto max-w-md text-left">
            <PaymentCharge dict={dict} payment={payment} />
          </div>
          <p className="mt-md text-body-large text-ink-primary dark:text-ink-dark-primary">
            {underReview ? dict.payment.underReviewTitle : dict.payment.waiting}
          </p>
          <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
            {underReview ? dict.payment.underReviewBody : dict.payment.waitingHint}
          </p>
          {payment.expiresAt && !underReview ? (
            <p className="mt-md text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              <CountdownTimer
                deadline={payment.expiresAt.toISOString()}
                clockOffsetMs={serverClockOffsetMs()}
                label={dict.payment.ttlLabel}
                expiredLabel={dict.payment.expiredTitle}
                className="font-semibold text-warning dark:text-warning-dark"
              />
            </p>
          ) : null}
          {/* Every method finishes on the gateway's page, bank transfer and USSD included. */}
          {!underReview ? (
            <div className="mt-lg rounded-md bg-surface-muted p-lg text-left dark:bg-surface-dark-muted">
              <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.checkoutLinkLabel}
              </p>
              <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.checkoutLinkHint}
              </p>
              <button
                type="button"
                disabled={busy}
                onClick={() => void resumeCheckout(payment)}
                className="mt-md w-full rounded-md border border-brand-primary px-xl py-sm text-label-large text-brand-primary transition-colors duration-normal ease-standard hover:bg-brand-primary/10 disabled:opacity-50 dark:border-brand-secondary dark:text-brand-secondary"
                data-testid="pay-open-checkout"
              >
                {busy ? dict.common.loading : dict.payment.openCheckout}
              </button>
              {otherWaysOnCheckout ? (
                <p
                  className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary"
                  data-testid="pay-change-method"
                >
                  {dict.payment.changeMethodHint}
                </p>
              ) : null}
              {checkoutLink ? (
                <a
                  href={checkoutLink}
                  target="_blank"
                  rel="noreferrer"
                  className="mt-sm block break-all text-body-small text-brand-primary underline dark:text-brand-secondary"
                >
                  {checkoutLink}
                </a>
              ) : null}
            </div>
          ) : null}
          {payment.method === 'ussd' && session?.ussdCode ? (
            <div className="mt-lg rounded-md bg-surface-muted p-lg dark:bg-surface-dark-muted">
              <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.ussdInstructionLabel}
              </p>
              {session?.ussdCode ? (
                <p className="mt-xs text-title-large text-ink-primary dark:text-ink-dark-primary">
                  {session.ussdCode}
                </p>
              ) : null}
              <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.ussdInstructionHint}
              </p>
            </div>
          ) : null}
          {payment.method === 'bank_transfer' && session?.reference ? (
            <div className="mt-lg rounded-md bg-surface-muted p-lg text-left dark:bg-surface-dark-muted">
              <p className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.transferInstructionLabel}
              </p>
              <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.transferInstructionHint}
              </p>
              {reference ? (
                <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                  {dict.payment.transferReferenceLabel}: {reference}
                </p>
              ) : null}
            </div>
          ) : null}
          {error ? (
            <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
        </section>
        <div className="mt-lg">{backLink}</div>
      </div>
    );
  }

  // --- Checkout, first attempt or after a failed one: what paying would charge,
  // line by line from the server, then the method and the pay button. ---
  const failed = payment?.status === 'failed';
  const windowClosed = failed && payment?.failureReasonKey === WINDOW_CLOSED;
  const goesBack = failed && payment?.failureReasonKey === PROVIDER_GONE;
  const total = quote.data?.total;
  const canPay =
    PAYABLE.has(job.status) &&
    method !== undefined &&
    total !== undefined &&
    !quote.isFetching &&
    !quote.isError;
  const ctaLabel = failed
    ? total
      ? dict.payment.tryAgainTotal.replace('{amount}', formatMoney(total.amountMinor, total.currency))
      : dict.payment.tryAgain
    : total
      ? dict.payment.payCtaTotal.replace('{amount}', formatMoney(total.amountMinor, total.currency))
      : dict.payment.payCta;
  const discount = quote.data?.discount;
  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      {header}
      {goesBack ? (
        <section
          data-testid="pay-goes-back"
          className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
        >
          <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
            {dict.payment.goesBackTitle}
          </h2>
          <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">
            {dict.payment.goesBackBody}
          </p>
          <MoneyLeft dict={dict} locale={locale} text={dict.disputes.refundTimes} />
        </section>
      ) : failed ? (
        <section
          data-testid="pay-failed"
          className="mt-xxl rounded-lg border border-error bg-error/10 p-xl dark:border-error-dark dark:bg-error-dark/20"
        >
          <h2 className="text-title-large text-error dark:text-error-dark">
            {windowClosed ? dict.payment.expiredTitle : dict.payment.failureTitle}
          </h2>
          <p className="mt-sm text-body-large text-ink-primary dark:text-ink-dark-primary">
            {windowClosed ? dict.payment.expiredBody : dict.payment.failureBody}
          </p>
          <MoneyLeft dict={dict} locale={locale} text={dict.payment.expiredMoneyLeft} />
        </section>
      ) : null}
      <section className="mt-xxl rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised">
        <div className="mb-lg">
          {quote.data ? (
            <ChargeBreakdown dict={dict} charge={quote.data} />
          ) : quoteWanted && !quote.isError ? (
            <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              {dict.common.loading}
            </p>
          ) : null}
          {quote.isError ? (
            <div role="alert" className="mt-sm flex flex-wrap items-center justify-between gap-md">
              <p className="text-body-small text-error dark:text-error-dark">
                {payErrorText(dict, quote.error)}
              </p>
              <button
                type="button"
                onClick={() => void quote.refetch()}
                className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
              >
                {dict.common.retry}
              </button>
            </div>
          ) : null}
        </div>
        <p className="mb-lg text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {dict.payment.heldNote}
        </p>
        {verificationRequired || !promosOn ? null : promoCode !== null ? (
          <div className="mb-lg flex flex-wrap items-center justify-between gap-md rounded-md border border-outline p-md dark:border-outline-dark">
            <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {discount
                ? dict.payment.promoApplied
                    .replace('{code}', promoCode)
                    .replace('{amount}', formatMoney(discount.amountMinor, discount.currency))
                : promoCode}
            </span>
            <button
              type="button"
              onClick={removePromo}
              disabled={busy}
              className="text-label-large text-brand-primary hover:underline disabled:opacity-50 dark:text-brand-secondary"
            >
              {dict.payment.promoRemove}
            </button>
          </div>
        ) : (
          <form
            className="mb-lg flex flex-wrap items-end gap-sm"
            onSubmit={(e) => {
              e.preventDefault();
              void applyPromo();
            }}
          >
            <label className="flex min-w-0 flex-1 flex-col gap-xs">
              <span className="text-label-medium text-ink-secondary dark:text-ink-dark-secondary">
                {dict.payment.promoLabel}
              </span>
              <input
                value={promoInput}
                onChange={(e) => setPromoInput(e.target.value)}
                placeholder={dict.payment.promoPlaceholder}
                autoCapitalize="characters"
                className="rounded-md border border-outline bg-surface px-md py-sm text-body-medium text-ink-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary"
              />
            </label>
            <button
              type="submit"
              disabled={busy || promoInput.trim() === ''}
              className="rounded-md border border-brand-primary px-lg py-sm text-label-large text-brand-primary transition-colors duration-normal ease-standard hover:bg-brand-primary/10 disabled:opacity-50 dark:border-brand-secondary dark:text-brand-secondary"
            >
              {dict.payment.promoApply}
            </button>
          </form>
        )}
        {verificationRequired ? (
          <div className="rounded-md border border-warning bg-warning/10 p-lg dark:border-warning-dark dark:bg-warning-dark/20">
            <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {dict.errors.ERR_VERIFICATION_REQUIRED}
            </p>
            <Link
              href={`/${locale}/verify`}
              className="mt-sm inline-block rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
            >
              {dict.verify.title}
            </Link>
          </div>
        ) : (
          <>
            {methods ? (
              <MethodPicker
                dict={dict}
                methods={methods}
                networks={networks}
                method={method}
                onChange={pickMethod}
              />
            ) : null}
            <button
              type="button"
              disabled={busy || !canPay}
              onClick={() => void pay()}
              data-testid="pay-submit"
              className="mt-lg w-full rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
            >
              {ctaLabel}
            </button>
          </>
        )}
        {error ? (
          <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
      </section>
      <div className="mt-lg">{backLink}</div>
    </div>
  );
}
