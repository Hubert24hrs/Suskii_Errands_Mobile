// What a person typed for a verification step, as `get_kyc_step_payload` returns it: one flat
// JSON object (the ID type and number for `government_id`; an address, a guarantor or a
// description for the answer steps). Pure and import-free at runtime, so `node --test` loads it.

import type {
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

/** The steps whose answer is typed and not uploaded, so only this read shows it. */
const TYPED_STEPS = new Set(['government_id', 'address', 'guarantor', 'credentials']);

/** The order a reviewer reads them in. A key not listed follows, alphabetically. */
const FIELD_ORDER = [
  'id_type',
  'id_number',
  'issuing_country',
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

/** Null when nothing is on file: the step was never answered, or its number was let go. */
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

/**
 * A typed ID number has no upload of its own. The photograph it is checked against belongs to
 * the same person's `id_document_capture` step, so the number's item carries those documents and
 * the officer sees both in one place.
 */
export function withSiblingDocuments(items: VerificationQueueItem[]): VerificationQueueItem[] {
  const captured = new Map<string, string[]>();
  for (const item of items) {
    if (item.stepKind === 'id_document_capture' && (item.uploadRefs?.length ?? 0) > 0) {
      captured.set(item.subjectId, item.uploadRefs ?? []);
    }
  }
  return items.map((item) =>
    item.stepKind === 'government_id' &&
    (item.uploadRefs?.length ?? 0) === 0 &&
    captured.has(item.subjectId)
      ? { ...item, uploadRefs: captured.get(item.subjectId) }
      : item,
  );
}

/**
 * The live queue first, then what was decided in this tab. A row that is back in the queue was
 * sent again, so it always wins over the decision remembered for it, and that decision is let go
 * once the new submission has been seen.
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
