// Why a verification step is refused, or an approval taken back: the console's own names for it, and
// the keys the server and the apps know it by. Pure and import-free, so `node --test` loads it.

/**
 * A rejection the person cannot read is one they cannot act on, so these are the keys every app has
 * words for (audit 2026-10-13, Z.10).
 */
export const KYC_REJECTION_KEYS: Readonly<Record<string, string>> = {
  docUnreadable: 'kycRejectDocUnreadable',
  docExpired: 'kycRejectDocExpired',
  mismatch: 'kycRejectMismatch',
  failedLiveness: 'kycRejectFailedLiveness',
  other: 'kycRejectOther',
};

/** The console's name for a key the server sends, or undefined for one it has no words for. */
export function reasonOfKey(key: string | undefined): string | undefined {
  return Object.keys(KYC_REJECTION_KEYS).find((name) => KYC_REJECTION_KEYS[name] === key);
}

/**
 * What an approval may be taken back for (`reopen_kyc_step` takes these four and no other), and what
 * either half of an ID may be refused for. The fifth one belongs to a face check.
 */
export const ID_REASONS = ['docUnreadable', 'docExpired', 'mismatch', 'other'] as const;
export type IdReason = (typeof ID_REASONS)[number];

/** The steps whose approval can be taken back: what the person can send again. A face check is a
 * company's verdict, and a payout account has a check of its own. */
const CAN_BE_TAKEN_BACK: readonly string[] = [
  'government_id',
  'id_document_capture',
  'police_clearance',
  'address',
  'guarantor',
  'credentials',
  'vehicle_documents',
];

export function canBeTakenBack(stepKind: string): boolean {
  return CAN_BE_TAKEN_BACK.includes(stepKind);
}
