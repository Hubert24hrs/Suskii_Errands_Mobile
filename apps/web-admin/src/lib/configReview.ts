// Who may decide a proposed change. Pure and import-free at runtime (type imports only), so
// `node --test` can load it.

import type { ConfigChange } from '../mocks/types';

/** Why this person cannot give that answer. */
export type ReviewBar = 'proposed' | 'ownAccess' | 'signed';

/**
 * What `review_config_change` refuses. Nobody says yes or no to their own proposal, or to a change
 * of their own staff access. Whoever has approved a change cannot approve it again, and can still
 * refuse it, or one person could neither finish a change nor let it go.
 */
export function reviewBar(
  change: ConfigChange,
  adminId: string | undefined,
  approve: boolean,
): ReviewBar | null {
  if (adminId === undefined) return null;
  if (change.proposedByAdminId === adminId) return 'proposed';
  if (change.target === 'admin_user' && change.targetKey === adminId) return 'ownAccess';
  if (approve && change.approverIds?.includes(adminId)) return 'signed';
  return null;
}

/** How many more people have to approve it before it takes effect. */
export function approvalsLeft(change: ConfigChange): number {
  return Math.max(1, (change.approvalsRequired ?? 1) - (change.approverIds?.length ?? 0));
}
