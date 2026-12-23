// Who may go past the password step. Pure and import-free at runtime (type imports only), so
// `node --test` can load it.

import type { AdminRole } from '../../mocks/types';

/** The one Supabase Auth method this needs. */
export interface SignOutOnly {
  signOut(options: { scope: 'local' }): Promise<unknown>;
}

/**
 * False for an account with no staff role, which is signed out again here and nowhere else: it
 * is a customer's or provider's own account, and they may be using it in the app.
 */
export async function admitStaff(
  auth: SignOutOnly,
  roles: readonly AdminRole[],
): Promise<boolean> {
  if (roles.length > 0) return true;
  await auth.signOut({ scope: 'local' });
  return false;
}
