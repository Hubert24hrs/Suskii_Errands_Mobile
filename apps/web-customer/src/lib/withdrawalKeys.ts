// The key a withdrawal goes out under, kept until the server has said yes to it: the same amount
// asked for again without an answer is still that one withdrawal, also after the page was left or
// loaded again. In this tab only and for an hour: the next day's is another withdrawal, which the
// server would take for the first. Signing out takes them along (session.ts).

import { newIdempotencyKey } from './idempotency';

const KEY = 'suskii.withdrawalKeys';
const KEPT_FOR_MS = 60 * 60 * 1000;

type Kept = Record<string, { key: string; at: number }>;

/** What the browser would not store: these last until the page is loaded again. */
let notStored: Kept = {};

function kept(): Kept {
  try {
    const stored = JSON.parse(globalThis.sessionStorage?.getItem(KEY) ?? 'null') as Kept | null;
    return { ...notStored, ...stored };
  } catch {
    return { ...notStored };
  }
}

function keep(keys: Kept): void {
  notStored = {};
  try {
    globalThis.sessionStorage.setItem(KEY, JSON.stringify(keys));
  } catch {
    notStored = keys;
  }
}

/** `withdrawal` names what is asked for: which balance, how much, in what currency. */
export function withdrawalKey(withdrawal: string, now: number = Date.now()): string {
  const keys = kept();
  const last = keys[withdrawal];
  const key = last && now - last.at < KEPT_FOR_MS ? last.key : newIdempotencyKey();
  keep({ ...keys, [withdrawal]: { key, at: now } });
  return key;
}

export function forgetWithdrawalKey(withdrawal: string): void {
  const keys = kept();
  delete keys[withdrawal];
  keep(keys);
}
