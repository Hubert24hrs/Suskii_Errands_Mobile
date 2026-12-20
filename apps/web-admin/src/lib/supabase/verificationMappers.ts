// What a person typed for a verification step, as `get_kyc_step_payload` returns it: one flat
// JSON object (the ID type and number for `government_id`; an address, a guarantor or a
// description for the answer steps). Pure and import-free at runtime, so `node --test` loads it.

import type { StepDetailField, VerificationQueueItem } from '@/mocks/types';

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
