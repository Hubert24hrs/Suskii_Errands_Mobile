// Tunables + shared plumbing for the mock layer: simulated latency, offline
// mode, failure injection, the idempotency store, a tiny event emitter, and
// the server-side money simulation (mirrors packages/suskii_data mock
// behavior/server_sim). All money math lives here — never in components.

import { AppError, ErrorCodes } from './errors';
import type { CustomerCharge, JobEarnings, Money } from './types';

export interface MockBehavior {
  latencyMs: number;
  offline: boolean;
  /** What is sent under an idempotency key is done, and the answer is lost on the way back. */
  answersLost: boolean;
  /** Who is signed in cannot be read, while everything else can. */
  profileUnread: boolean;
  failNextCalls: number;
  currentUserId: string;
  /** Liveness capture fails with a reason key — demos the failure path. */
  failLiveness: boolean;
  /** Simulated review time before a verification session flips to verified. */
  kycReviewDelayMs: number;
  /** The server's switch `kyc.id_details`: the ID form asks for the name and the birth date as printed
   * on the ID. */
  idDetailsAsked: boolean;
  /**
   * Skew of the simulated server clock vs the device clock (bootstrap
   * serverTime). Non-zero by default to prove the server-clock mechanism.
   */
  serverClockSkewMs: number;
  /** Overrides per-category offer TTL. Null → category's offerTtlSeconds. */
  offerTtlOverrideMs: number | null;
  /** Simulated gateway delay before an initialized payment confirms. */
  paymentConfirmDelayMs: number;
  /** The next initialized payment confirms as FAILED instead of HELD. */
  failNextPayment: boolean;
  /**
   * No agreed errand can be paid, and money from an open payment goes back: the provider may not
   * work any more.
   */
  providerMayNotWork: boolean;
  /** Simulated ops-review delay before a dispute resolves. */
  disputeResolveDelayMs: number;
  /** Simulated delay before AI triage replies to a support ticket. */
  supportTriageDelayMs: number;
  /** Staggered arrival delays for simulated incoming offers. */
  offerArrivalDelaysMs: number[];
  /** Delay before the mock provider responds to a customer counter-offer. */
  providerResponseDelayMs: number;
  /**
   * Finance-approval thresholds for withdrawals, in minor units per
   * currency (configurable per country, like the backend rule).
   */
  withdrawalApprovalThresholds: Record<string, number>;
  /** Mirrors `customer_verification_required` (remote config, default off):
   * verification is for service providers unless a country turns it on. */
  customerVerificationRequired: boolean;
  /** Refuses a visitor what a real backend refuses them, and the site asks them to sign in. Off,
   * the mock lets anybody do anything: it starts signed out and forgets its session on a reload. */
  visitorsSignIn: boolean;
  /** Suskii Meet is on for the account (`meet.v5`). Off, /meet is the list of meet-ups. */
  meetOn: boolean;
  /** Off, the account has never given Meet a date of birth. */
  meetAgeGiven: boolean;
  /** The account left Meet's sign-up after the photo: kept as waiting for staff, told as not finished. */
  meetSignUpLeft: boolean;
  /** The store that charges the account for a Meet plan. */
  meetPlanStore: 'play_store' | 'app_store' | null;
  /** What Meet refuses the account with. It may still delete its profile, and undo a block unless
   * the account cannot use Meet at all. */
  meetRefusal: 'ERR_MEET_SUSPENDED' | 'ERR_MEET_GUIDELINES_OUTDATED' | 'ERR_MEET_UNAVAILABLE' | null;
  /** The account's blocked Meet profiles cannot be read, while everything else can. */
  meetBlocksUnread: boolean;
}

/**
 * What a browser test changes on the page it drives, as JSON of the switches above:
 * `localStorage['suskii.mock.behavior'] = '{"offline":true}'`. Read at every use, so it can change
 * while the page is open, and it wins for as long as it is there. The mock has no console to set a
 * switch from.
 */
function overrides(): Partial<MockBehavior> {
  if (typeof window === 'undefined') return {};
  try {
    const parsed: unknown = JSON.parse(window.localStorage.getItem('suskii.mock.behavior') ?? '{}');
    return typeof parsed === 'object' && parsed !== null ? parsed : {};
  } catch {
    return {};
  }
}

const defaults: MockBehavior = {
  latencyMs: 450,
  offline: false,
  answersLost: false,
  profileUnread: false,
  failNextCalls: 0,
  currentUserId: 'user-ada',
  customerVerificationRequired: false,
  visitorsSignIn: false,
  meetOn: false,
  meetAgeGiven: true,
  meetSignUpLeft: false,
  meetPlanStore: null,
  meetRefusal: null,
  meetBlocksUnread: false,
  failLiveness: false,
  kycReviewDelayMs: 4000,
  idDetailsAsked: false,
  serverClockSkewMs: 7000,
  offerTtlOverrideMs: null,
  paymentConfirmDelayMs: 3000,
  failNextPayment: false,
  providerMayNotWork: false,
  disputeResolveDelayMs: 5000,
  supportTriageDelayMs: 2000,
  offerArrivalDelaysMs: [5000, 9000, 13000],
  providerResponseDelayMs: 4000,
  withdrawalApprovalThresholds: { NGN: 50000000, USD: 50000 },
};

export const mockBehavior: MockBehavior = new Proxy(defaults, {
  get(target, name, receiver) {
    const set = overrides();
    return name in set ? set[name as keyof MockBehavior] : Reflect.get(target, name, receiver);
  },
});

export function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/** Simulated network gate: latency, then offline/failure injection. */
export async function gate(): Promise<void> {
  await sleep(mockBehavior.latencyMs);
  if (mockBehavior.offline) {
    throw new AppError(ErrorCodes.network);
  }
  if (mockBehavior.failNextCalls > 0) {
    mockBehavior.failNextCalls--;
    throw new AppError(ErrorCodes.internal);
  }
}

/** Minimal multicast emitter standing in for the Dart broadcast streams. */
export class Emitter<T> {
  private readonly listeners = new Set<(value: T) => void>();

  subscribe(listener: (value: T) => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  emit(value: T): void {
    for (const listener of [...this.listeners]) listener(value);
  }
}

/**
 * The backend's idempotency layer (`private.idempotency_claim`): a key belongs to one user and
 * names one operation. The same key for the same operation and arguments replays the first
 * result; for different arguments, or another operation, it is refused with
 * ERR_IDEMPOTENCY_KEY_REUSED. Only successes are stored. One store for every repository, as on
 * the server.
 */
export class IdempotencyStore {
  private readonly results = new Map<string, { operation: string; argsHash: string; value: unknown }>();

  async run<T>(
    userId: string,
    operation: string,
    key: string,
    argsHash: string,
    fn: () => Promise<T> | T,
  ): Promise<T> {
    const storageKey = `${userId}:${key}`;
    const cached = this.results.get(storageKey);
    if (cached !== undefined) {
      if (cached.operation !== operation || cached.argsHash !== argsHash) {
        throw new AppError(ErrorCodes.idempotencyKeyReused);
      }
      return cached.value as T;
    }
    const value = await fn();
    this.results.set(storageKey, { operation, argsHash, value });
    return value;
  }
}

export const idempotencyStore = new IdempotencyStore();

/**
 * Integer-math money rounding exactly as the server's ledger does it:
 * round half-even at minor units.
 */
export function roundHalfEven(numerator: number, denominator: number): number {
  const quotient = Math.trunc(numerator / denominator);
  const remainder = numerator % denominator;
  const twice = remainder * 2;
  if (twice > denominator) return quotient + 1;
  if (twice < denominator) return quotient;
  return quotient % 2 === 0 ? quotient : quotient + 1;
}

/** The service charge the server adds to the price (`service_charge_bps` in
 * remote config, ADR-0040). The customer sees it; the provider never does. */
export const SERVICE_CHARGE_BPS = 500;

/** The commission the server takes from the price (`commission_rate_bps` in
 * remote config). The provider sees it; the customer never does. */
export const COMMISSION_RATE_BPS = 1000;

/** `private.apply_bps`: a rate applied to an amount, rounded half-even. */
export function applyBps(amountMinor: number, bps: number): number {
  return roundHalfEven(amountMinor * bps, 10000);
}

/**
 * `private.customer_charge`: what the customer pays, line by line. The
 * service charge is on the agreed price before any promo, and the goods money
 * carries no fee because the platform bears the gateway's fees (ADR-0034).
 */
export function simulateCustomerCharge(
  price: Money,
  options?: { discount?: Money; goodsMoney?: Money; serviceChargeBps?: number },
): CustomerCharge {
  const currency = price.currency;
  const money = (amountMinor: number): Money => ({ amountMinor, currency });
  const serviceChargeBps = options?.serviceChargeBps ?? SERVICE_CHARGE_BPS;
  const serviceCharge = applyBps(price.amountMinor, serviceChargeBps);
  const discount = options?.discount?.amountMinor ?? 0;
  const goodsMoney = options?.goodsMoney?.amountMinor ?? 0;
  return {
    price,
    discount: money(discount),
    serviceChargeBps,
    serviceCharge: money(serviceCharge),
    goodsMoney: money(goodsMoney),
    goodsMoneyFee: money(0),
    total: money(price.amountMinor - discount + serviceCharge + goodsMoney),
  };
}

/**
 * The provider's side of a job, as `start_payment` snapshots it on the job:
 * the commission on the agreed price and the net the provider receives.
 */
export function simulateJobEarnings(
  jobId: string,
  price: Money,
  options?: { commissionRateBps?: number; estimatedGatewayFee?: Money; tip?: Money },
): JobEarnings {
  const commissionRateBps = options?.commissionRateBps ?? COMMISSION_RATE_BPS;
  const commission = applyBps(price.amountMinor, commissionRateBps);
  return {
    jobId,
    price,
    commissionRateBps,
    commission: { amountMinor: commission, currency: price.currency },
    net: { amountMinor: price.amountMinor - commission, currency: price.currency },
    estimatedGatewayFee: options?.estimatedGatewayFee,
    tip: options?.tip,
  };
}

/**
 * `private.mask_phone`: the calling code and the last four digits, which is what somebody needs
 * to recognise their own number (`+2348031234567` becomes `+234••••••4567`).
 */
export function simulateMaskPhone(e164: string): string {
  if (e164.length <= 8) {
    const keep = Math.min(e164.length, 2);
    return '•'.repeat(e164.length - keep) + e164.slice(e164.length - keep);
  }
  return e164.slice(0, 4) + '•'.repeat(e164.length - 8) + e164.slice(-4);
}

/**
 * The number `set_contact_phone` stores for `input`, or null where it raises
 * ERR_INVALID_ARGUMENT: E.164 as `private.normalise_phone` reads it (spaces, brackets and dashes
 * ignored), or a national number with a single trunk 0, completed with `callingCode`, the calling
 * code of the account's country (`234`).
 */
export function simulateContactPhoneInput(input: string, callingCode?: string): string | null {
  const e164 = /^\+[1-9][0-9]{6,14}$/;
  const typed = input.replace(/[\s()-]/g, '');
  if (e164.test(typed)) return typed;
  if (callingCode === undefined || !/^0[1-9][0-9]*$/.test(typed)) return null;
  const completed = `+${callingCode}${typed.slice(1)}`;
  return e164.test(completed) ? completed : null;
}
