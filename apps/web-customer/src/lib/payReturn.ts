// The gateway sends the customer back to `/pay/return` (the backend's
// default redirect is `${PUBLIC_SITE_URL}/pay/return`), carrying our
// reference (`tx_ref=suskii-<payment id>`) but not the job. The pay page
// remembers which job it sent to the gateway, in this tab only, so the
// return can land back on that job's payment page.

const KEY = 'suskii.payReturn';
const REFERENCE_PREFIX = 'suskii-';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface PayReturn {
  paymentId: string;
  jobId: string;
}

export function rememberPayReturn(value: PayReturn): void {
  try {
    globalThis.sessionStorage?.setItem(KEY, JSON.stringify(value));
  } catch {
    // Storage refused (private mode): the return page falls back to the list.
  }
}

export function recallPayReturn(): PayReturn | undefined {
  try {
    const raw = globalThis.sessionStorage?.getItem(KEY);
    if (!raw) return undefined;
    const parsed = JSON.parse(raw) as Partial<PayReturn>;
    if (typeof parsed.paymentId === 'string' && typeof parsed.jobId === 'string') {
      return { paymentId: parsed.paymentId, jobId: parsed.jobId };
    }
  } catch {
    // Unreadable: treat as nothing remembered.
  }
  return undefined;
}

/** The payment id from the return URL: `payment_id`, or our gateway
 * reference `tx_ref=suskii-<id>`. Anything that is not a UUID is ignored. */
export function paymentIdFromReturn(params: {
  payment_id?: string | string[];
  tx_ref?: string | string[];
}): string | undefined {
  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const direct = first(params.payment_id);
  if (direct && UUID.test(direct)) return direct;
  const reference = first(params.tx_ref);
  if (reference?.startsWith(REFERENCE_PREFIX)) {
    const id = reference.slice(REFERENCE_PREFIX.length);
    if (UUID.test(id)) return id;
  }
  return undefined;
}
