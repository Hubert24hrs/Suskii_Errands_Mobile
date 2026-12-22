// Who may decide a proposed change. Pure and import-free at runtime (type imports only), so
// `node --test` can load it.

import type { ConfigChange } from '../mocks/types';

/** Why this person cannot approve or refuse a change. */
export type ReviewBar = 'proposed' | 'ownAccess' | 'signed';

/**
 * The three cases `review_config_change` refuses, whether the answer is yes or no: the person
 * proposed the change, it is to their own staff access, or they have approved it already.
 */
export function reviewBar(change: ConfigChange, adminId: string | undefined): ReviewBar | null {
  if (adminId === undefined) return null;
  if (change.proposedByAdminId === adminId) return 'proposed';
  if (change.target === 'admin_user' && change.targetKey === adminId) return 'ownAccess';
  if (change.approverIds?.includes(adminId)) return 'signed';
  return null;
}

/** How many more people have to approve it before it takes effect. */
export function approvalsLeft(change: ConfigChange): number {
  return Math.max(1, (change.approvalsRequired ?? 1) - (change.approverIds?.length ?? 0));
}
