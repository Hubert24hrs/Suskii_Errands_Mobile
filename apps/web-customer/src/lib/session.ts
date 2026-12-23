// Who this browser is signed in as, and when that person changes.

export type Session =
  | { status: 'unknown' }
  | { status: 'signed_out' }
  | { status: 'signed_in'; userId: string };

/** The session once `userId`, or nobody, is known to be signed in. The same object back when
 * nothing changed: a refreshed token is the same person. */
export function nextSession(before: Session, userId: string | null): Session {
  if (userId === null) return before.status === 'signed_out' ? before : { status: 'signed_out' };
  const same = before.status === 'signed_in' && before.userId === userId;
  return same ? before : { status: 'signed_in', userId };
}

/** Somebody signed out, or another account took their place. Not the first answer after the page
 * opens, and not a visitor who signs in: what a visitor typed is still theirs. */
export function somebodyLeft(before: Session, after: Session): boolean {
  return before.status === 'signed_in' && after !== before;
}

/** Everything the site keeps in `sessionStorage` is about the person using the tab: the page they
 * were on their way to, a request they had not posted, the payment they were making. What belongs
 * to the browser (the theme, that it was asked for an address) is in `localStorage` and stays. */
export function forgetPersonInTab(): void {
  try {
    const storage = globalThis.sessionStorage;
    if (!storage) return;
    for (const key of Object.keys(storage)) {
      if (key.startsWith('suskii.')) storage.removeItem(key);
    }
  } catch {
    // Storage refused: nothing was kept there either.
  }
}
