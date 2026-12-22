// What a visitor typed into the request form, kept while they sign in: that leaves the page, and
// Google leaves the site. In this tab only and for an hour, until the request is posted or the
// person signs out. Nothing is kept unless they go to sign in.

import type { GeoPoint, Urgency } from '@/mocks/types';

const KEY = 'suskii.requestDraft';
const KEPT_FOR_MS = 60 * 60 * 1000;

export interface RequestDraft {
  accountType: 'individual' | 'business';
  categoryId: string;
  customLabel: string;
  description: string;
  pickupLabel: string;
  pickupPoint?: GeoPoint;
  landmark: string;
  destinationLabel: string;
  destinationPoint?: GeoPoint;
  urgency: Urgency;
  scheduleMode: 'now' | 'later';
  scheduledAt: string;
  /** The currency the amounts were typed in: 1500 francs is not 1500 kobo. */
  currency: string;
  preferredPriceMinor: number | null;
  itemFloatMinor: number | null;
  declaredValueMinor: number | null;
}

/** `page` is the form's own address, query included: another service's link starts a new form. */
export function keepRequestDraft(page: string, form: RequestDraft, now: number = Date.now()): void {
  try {
    globalThis.sessionStorage?.setItem(KEY, JSON.stringify({ page, form, keptAt: now }));
  } catch {
    // Storage refused (private mode): the form starts again, as it always did.
  }
}

export function keptRequestDraft(page: string, now: number = Date.now()): RequestDraft | undefined {
  try {
    const kept = JSON.parse(globalThis.sessionStorage?.getItem(KEY) ?? 'null') as {
      page?: string;
      form?: RequestDraft;
      keptAt?: number;
    } | null;
    if (!kept?.form || kept.page !== page) return undefined;
    return now - (kept.keptAt ?? 0) < KEPT_FOR_MS ? kept.form : undefined;
  } catch {
    return undefined;
  }
}

export function forgetRequestDraft(): void {
  try {
    globalThis.sessionStorage?.removeItem(KEY);
  } catch {
    // Nothing was kept either.
  }
}
