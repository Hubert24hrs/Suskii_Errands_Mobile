// What a person sent for a verification step, as `get_kyc_step_payload` returns it: for the two
// steps of an ID everything that is on file about that ID, and for the steps that are answered in
// words one flat JSON object (an address, a guarantor, a description). Pure and import-free at
// runtime, so `node --test` loads it.

import type {
  DecidedStep,
  IdCase,
  IdDetails,
  IdHalf,
  IdPhoto,
  KycStepStatus,
  OpenedDocument,
  StepDetailField,
  VerificationKind,
  VerificationQueueItem,
} from '@/mocks/types';

/** The tab each verification step is reviewed under. A step not listed is a provider detail. */
export const KIND_OF_STEP: Readonly<Record<string, VerificationKind>> = {
  government_id: 'id_document',
  id_document_capture: 'id_document',
  customer_facial: 'facial',
  provider_facial: 'facial',
  police_clearance: 'police_clearance',
  vehicle_documents: 'vehicle_document',
  address: 'provider_details',
  guarantor: 'provider_details',
  credentials: 'provider_details',
  payout_account: 'provider_details',
};

/** Every tab of the page. A kind left out of it is a queue nobody can see. */
export const VERIFICATION_TABS: readonly VerificationKind[] = [
  'id_document',
  'facial',
  'police_clearance',
  'vehicle_document',
  'provider_details',
  'business_document',
];

/** The rows of one tab, and how many of them still wait for a decision. */
export function tabOf(
  items: readonly VerificationQueueItem[],
  kind: VerificationKind,
): { rows: VerificationQueueItem[]; waiting: number } {
  const rows = items.filter((item) => item.kind === kind);
  return {
    rows,
    waiting: rows.filter((r) => r.status !== 'approved' && r.status !== 'rejected').length,
  };
}

/** The steps whose answer is typed and not uploaded, so only this read shows it. An ID number is not
 * among them: it is read together with its photo (`mapIdPayload`). */
const TYPED_STEPS = new Set(['address', 'guarantor', 'credentials']);

/** The order a reviewer reads them in. A key not listed follows, alphabetically. */
const FIELD_ORDER = [
  'name',
  'phone_e164',
  'relationship',
  'line1',
  'line2',
  'city',
  'state',
  'landmark',
  'description',
];

export function stepHasTypedDetails(stepKind: string | undefined): boolean {
  return stepKind !== undefined && TYPED_STEPS.has(stepKind);
}

/** Null when nothing is on file: the step was never answered. */
export function mapStepDetails(payload: unknown): StepDetailField[] | null {
  if (payload === null || typeof payload !== 'object' || Array.isArray(payload)) return null;
  const fields: StepDetailField[] = [];
  for (const [key, value] of Object.entries(payload as Record<string, unknown>)) {
    if (typeof value === 'string' || typeof value === 'number') {
      const text = String(value).trim();
      if (text !== '') fields.push({ key, value: text });
    }
  }
  const rank = (key: string): number => {
    const at = FIELD_ORDER.indexOf(key);
    return at === -1 ? FIELD_ORDER.length : at;
  };
  fields.sort((a, b) => rank(a.key) - rank(b.key) || a.key.localeCompare(b.key));
  return fields.length > 0 ? fields : null;
}

// ---------------------------------------------------------------------------
// One person's ID
// ---------------------------------------------------------------------------

type Row = Record<string, unknown>;

const rowOf = (value: unknown): Row | undefined =>
  value !== null && typeof value === 'object' && !Array.isArray(value) ? (value as Row) : undefined;

const textOf = (value: unknown): string | undefined =>
  typeof value === 'string' && value.trim() !== '' ? value : undefined;

const dateOf = (value: unknown): Date | undefined => {
  const text = textOf(value);
  return text === undefined ? undefined : new Date(text);
};

const STATUSES: readonly string[] = [
  'not_started',
  'consent_pending',
  'in_progress',
  'in_review',
  'verified',
  'rejected',
  'expired',
] satisfies KycStepStatus[];

function mapHalf(value: unknown): IdHalf | null {
  const row = rowOf(value);
  const stepId = textOf(row?.['step_id']);
  if (row === undefined || stepId === undefined) return null;
  const status = String(row['status']);
  return {
    stepId,
    status: STATUSES.includes(status) ? (status as KycStepStatus) : 'not_started',
    reasonKey: textOf(row['reason_key']),
    submittedAt: dateOf(row['submitted_at']),
    // As it came. A Date would cut its microseconds, and then no approval could be taken back.
    reviewedAt: textOf(row['reviewed_at']),
  };
}

function mapPhoto(value: unknown): IdPhoto | null {
  const half = mapHalf(value);
  if (half === null) return null;
  const refs = rowOf(value)?.['upload_refs'];
  const named = Array.isArray(refs) ? refs.filter((ref): ref is string => textOf(ref) !== undefined) : [];
  return { ...half, uploadRefs: [...new Set(named)] };
}

/**
 * What the server answers for either step of an ID. Null when there is nothing to show: that is the
 * answer for the number's step once its number was let go.
 */
export function mapIdPayload(
  payload: unknown,
  personId: string,
): { idCase: IdCase; details: IdDetails | null } | null {
  const row = rowOf(payload);
  if (row === undefined) return null;
  const idNumber = textOf(row['id_number']);
  return {
    idCase: {
      personId,
      number: mapHalf(row['number']),
      photo: mapPhoto(row['photo']),
      numberOnFile: idNumber !== undefined,
      numberOnAnotherAccount: row['number_on_another_account'] === true,
    },
    details:
      idNumber === undefined
        ? null
        : {
            idType: textOf(row['id_type']) ?? '',
            idNumber,
            issuingCountry: textOf(row['issuing_country'])?.trim() ?? '',
            issuingCountryGiven: row['issuing_country_given'] === true,
            firstName: textOf(row['first_name']),
            lastName: textOf(row['last_name']),
            dateOfBirth: textOf(row['date_of_birth']),
          },
  };
}

/** A row of `kyc_decided_steps`. */
export function mapDecidedStep(row: Row): DecidedStep {
  return {
    stepId: String(row['step_id']),
    personId: String(row['user_id']),
    personName: textOf(row['person_name']),
    country: textOf(row['country_code'])?.trim() ?? '',
    stepKind: String(row['kind']),
    decision: row['decision'] === 'approved' ? 'approved' : 'rejected',
    reasonKey: textOf(row['reason_key']),
    reviewerName: textOf(row['reviewer_name']),
    reviewedAt: String(row['reviewed_at']),
  };
}

// ---------------------------------------------------------------------------
// The queue
// ---------------------------------------------------------------------------

/**
 * The live queue first, then the businesses that were decided in this tab. A row that is back in the
 * queue was sent again, so it always wins over the decision remembered for it, and that decision is
 * let go once the new submission has been seen.
 */
export function withRememberedDecisions(
  live: VerificationQueueItem[],
  decided: Map<string, VerificationQueueItem>,
): VerificationQueueItem[] {
  const waiting = new Set(live.map((item) => item.id));
  for (const item of live) {
    const remembered = decided.get(item.id);
    if (remembered && remembered.submittedAt.getTime() !== item.submittedAt.getTime()) {
      decided.delete(item.id);
    }
  }
  return [...live, ...[...decided.values()].filter((item) => !waiting.has(item.id))];
}

/**
 * True when what is waiting now is not what the officer had on screen: the step was sent again,
 * or a document they have not seen is on it. A step keeps its id when it is sent again, so the id
 * alone cannot tell.
 */
export function sentAgainSince(seen: VerificationQueueItem, now: VerificationQueueItem): boolean {
  if (seen.submittedAt.getTime() !== now.submittedAt.getTime()) return true;
  const known = new Set(seen.uploadRefs ?? []);
  return (now.uploadRefs ?? []).some((ref) => !known.has(ref));
}

const OUT_OF_DATE: readonly string[] = [
  'ERR_SENT_AGAIN',
  'ERR_ALREADY_REVIEWED',
  'ERR_ILLEGAL_TRANSITION',
];

/** Whether a refusal means the row on screen is old, so the page has to read the queue again. */
export function rowIsOutOfDate(code: string): boolean {
  return OUT_OF_DATE.includes(code);
}

/** Whether what was opened is still a document this item carries, and not one that was replaced. */
export function documentIsCurrent(opened: OpenedDocument, item: VerificationQueueItem): boolean {
  if (opened.itemId !== item.id) return false;
  if (opened.uploadRef === undefined || item.uploadRefs === undefined) return true;
  return item.uploadRefs.includes(opened.uploadRef);
}
