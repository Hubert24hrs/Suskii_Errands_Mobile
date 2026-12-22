// What a row of `payment_exceptions` means to the person who has to act on it: which words fit it,
// what its saved detail says, and whether closing it lets money move. Pure and import-free, so
// `node --test` loads it. The words themselves are in i18n.ts (`finance.exceptions`).

/** Every kind the table's CHECK allows. A test asks for a label and an instruction for each. */
export const PAYMENT_PROBLEM_KINDS = [
  'late_capture',
  'amount_mismatch',
  'currency_mismatch',
  'unknown_reference',
  'customer_overcharged',
  'refund_outcome_unknown',
  'refund_failed',
  'payout_held',
  'chargeback_contest',
  'chargeback_needs_review',
  'earnings_recognise_failed',
  'float_release_failed',
] as const;

export type PaymentProblemKind = (typeof PAYMENT_PROBLEM_KINDS)[number];

type Detail = Readonly<Record<string, unknown>>;

function text(value: unknown): string | undefined {
  if (typeof value === 'number') return String(value);
  if (typeof value !== 'string') return undefined;
  const trimmed = value.trim();
  return trimmed === '' ? undefined : trimmed;
}

/**
 * The key of the instruction and of the resolve warning. A late capture is five different things
 * (RB-03), and three of them must not be read as "refund it": the bank already took the money
 * back, the system refunds it by itself later, or only the second of two charges is to go back.
 */
export function problemTextKey(kind: string, detail: Detail): string {
  if (!(PAYMENT_PROBLEM_KINDS as readonly string[]).includes(kind)) return 'unknown';
  if (kind !== 'late_capture') return kind;
  if (detail['reason'] === 'charged_back') return 'late_capture_charged_back';
  if (detail['reason'] === 'charge_id_unknown') return 'late_capture_no_charge';
  if (text(detail['charge_id']) && text(detail['recorded_charge_id'])) {
    return 'late_capture_second_charge';
  }
  return kind;
}

export type ProblemFactKey =
  | 'reason'
  | 'why'
  | 'bankReason'
  | 'charge'
  | 'chargeToReturn'
  | 'chargeToKeep'
  | 'paymentReference'
  | 'refund'
  | 'payout'
  | 'job'
  | 'expected'
  | 'excess'
  | 'openedAgain'
  | 'lastNote';

export interface ProblemFact {
  key: ProblemFactKey;
  /** As the server wrote it. */
  value: string;
  /** Set for an amount, in the minor units of the row's own currency. */
  amountMinor?: number;
}

/** The parts of the saved detail a person needs, in the order they need them. */
export function problemFacts(kind: string, detail: Detail): ProblemFact[] {
  const facts: ProblemFact[] = [];
  const add = (key: ProblemFactKey, raw: unknown) => {
    const value = text(raw);
    if (value !== undefined) facts.push({ key, value });
  };
  const addAmount = (key: ProblemFactKey, raw: unknown) => {
    if (typeof raw === 'number' && Number.isSafeInteger(raw)) {
      facts.push({ key, value: String(raw), amountMinor: raw });
    } else {
      add(key, raw);
    }
  };

  // Three names for the same thing: the gateway's reason, a sweep's error, a chargeback's code.
  add('reason', detail['reason'] ?? detail['reason_key']);
  add('why', detail['why']);
  add('bankReason', detail['chargeback_reason']);
  if (problemTextKey(kind, detail) === 'late_capture_second_charge') {
    add('chargeToReturn', detail['charge_id']);
    add('chargeToKeep', detail['recorded_charge_id']);
  } else {
    add('charge', detail['charge_id']);
  }
  add('paymentReference', detail['charge_reference']);
  add('refund', detail['refund_id']);
  add('payout', detail['payout_id']);
  add('job', detail['request_id']);
  addAmount('expected', detail['expected']);
  addAmount('excess', detail['excess']);
  add('openedAgain', detail['reopened_at']);
  add('lastNote', detail['previous_resolution']);
  return facts;
}
