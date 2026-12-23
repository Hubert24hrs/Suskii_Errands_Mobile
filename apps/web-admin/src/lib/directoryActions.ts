// What staff can do to each kind of record in the directory. Pure and import-free at runtime
// (type imports only), so `node --test` can load it.

import type { DirectoryKind } from '../mocks/repositories';
import type { ManagedStatus } from '../mocks/types';

export interface DirectoryActions {
  suspend: boolean;
  /** Ends a suspension. Only a record that has one can lose it. */
  unsuspend: boolean;
  signOut: boolean;
}

/**
 * The server suspends a provider and a business, and nothing else: a customer account and a
 * vehicle have no suspension. A member of a business is suspended through their own provider
 * account, so one without an account cannot be.
 */
export function directoryActions(
  kind: DirectoryKind,
  record: { suspension?: unknown; isProvider?: boolean },
): DirectoryActions {
  const suspendable =
    kind === 'provider' || kind === 'business' || (kind === 'worker' && record.isProvider === true);
  const suspended = record.suspension !== undefined;
  return {
    suspend: suspendable && !suspended,
    unsuspend: suspendable && suspended,
    signOut: kind === 'user',
  };
}

/** A member of a business: an invitation, or a membership that ended, is not a suspension. */
export function memberStatus(membership: unknown, suspended: boolean): ManagedStatus {
  if (suspended) return 'suspended';
  return membership === 'invited' || membership === 'removed' ? membership : 'active';
}

/** Why staff sign somebody out: recorded with it, so each is a key the server accepts. */
export const SIGN_OUT_REASONS = [
  'account_at_risk',
  'device_lost',
  'asked_by_person',
  'abuse_report',
] as const;

export type SignOutReasonKey = (typeof SIGN_OUT_REASONS)[number];
