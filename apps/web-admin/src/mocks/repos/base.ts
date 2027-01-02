// Shared base for the admin mock repositories: behavior gate, idempotency
// store, server clock, session enforcement (30-min sliding expiry), the
// role × action PERMISSION matrix, reauth windows for sensitive actions,
// and the audit-write helper every mutation goes through.

import { serverNow } from '../../lib/serverClock';
import {
  gate,
  IdempotencyStore,
  REAUTH_WINDOW_MS,
  SESSION_TTL_MS,
  type MockBehavior,
} from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { AdminSession, AdminUser } from '../types';

/** Unsubscribe handle returned by every watch* method. */
export type Unsubscribe = () => void;

export { PERMISSIONS } from './permissions';
export type { AdminAction } from './permissions';
import { PERMISSIONS, type AdminAction } from './permissions';

/**
 * Actions that additionally require reauth() within the last 5 minutes
 * (approvals, resolutions, config changes, admin-user changes, document
 * views). ERR_REAUTH_REQUIRED otherwise.
 */
const SENSITIVE: ReadonlySet<AdminAction> = new Set([
  'verification.view_document',
  'verification.take_back',
  'payments.approve',
  'disputes.resolve',
  'config.propose',
  'config.approve',
  'adminUsers.manage',
  'services.manage',
  'aiUsage.manage',
  'aiUsage.controls',
  'meetVerification.view',
  'meetVerification.review',
  'meetSafety.act',
  'meetSafety.approve',
  'reports.act',
]);

export abstract class MockRepo {
  constructor(
    protected readonly db: MockDatabase,
    protected readonly behavior: MockBehavior,
  ) {}

  protected gate(): Promise<void> {
    return gate();
  }

  private readonly idempotency = new IdempotencyStore();

  /**
   * Runs a mutating call under an idempotency key. Same key + same argsHash
   * replays the stored result; same key + different argsHash throws
   * ERR_IDEMPOTENCY_KEY_REUSED.
   */
  protected idempotent<T>(
    operation: string,
    key: string,
    argsHash: string,
    run: () => Promise<T> | T,
  ): Promise<T> {
    return this.idempotency.run(operation, key, argsHash, run);
  }

  /** The simulated server clock — TTLs are always computed against this. */
  protected now(): Date {
    return serverNow();
  }

  /**
   * The current session, enforcing the 30-minute sliding expiry on every
   * call. Expired sessions are destroyed and fail with ERR_SESSION_EXPIRED.
   */
  protected get session(): AdminSession {
    const s = this.db.session;
    if (!s) throw new AppError(ErrorCodes.unauthenticated);
    const now = this.now();
    if (s.expiresAt.getTime() <= now.getTime()) {
      this.db.session = null;
      throw new AppError(ErrorCodes.sessionExpired);
    }
    s.expiresAt = new Date(now.getTime() + SESSION_TTL_MS);
    return s;
  }

  protected get currentAdmin(): AdminUser {
    const session = this.session;
    const admin = this.db.adminUsers[session.adminId];
    if (!admin || !admin.active) throw new AppError(ErrorCodes.unauthenticated);
    return admin;
  }

  /** Role check — every repo method starts here. */
  protected requirePermission(action: AdminAction): AdminUser {
    const admin = this.currentAdmin;
    if (!PERMISSIONS[action].includes(admin.role)) {
      throw new AppError(ErrorCodes.permissionDenied, {
        details: { action, role: admin.role },
      });
    }
    return admin;
  }

  /**
   * Permission + the 5-minute reauth window for sensitive actions
   * (SENSITIVE set). Returns the acting admin.
   */
  protected requireSensitive(action: AdminAction): AdminUser {
    const admin = this.requirePermission(action);
    if (SENSITIVE.has(action)) {
      const s = this.session;
      const sinceReauth = s.reauthenticatedAt
        ? this.now().getTime() - s.reauthenticatedAt.getTime()
        : Number.POSITIVE_INFINITY;
      if (sinceReauth > REAUTH_WINDOW_MS) {
        throw new AppError(ErrorCodes.reauthRequired, {
          details: { action },
        });
      }
    }
    return admin;
  }

  /**
   * The server's country scope (private.admin_may_read_country): a super admin or an unscoped
   * staff member reads every country, anyone else only those in country_scope.
   */
  protected inScope(admin: AdminUser, country: string): boolean {
    const roles = admin.roles ?? [admin.role];
    if (roles.includes('super_admin')) return true;
    const scope = admin.countryScope;
    if (scope === null || scope === undefined) return true;
    return scope.includes(country.toUpperCase());
  }

  /** Append-only audit write; every mutation calls this before returning. */
  protected audit(action: string, target: string, reason?: string): void {
    this.db.appendAudit(this.currentAdmin, action, target, reason);
  }
}
