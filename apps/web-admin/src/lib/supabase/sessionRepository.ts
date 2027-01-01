// Admin sign-in against Supabase Auth: password, then a TOTP second factor.
// Every admin function requires aal2 (private.has_admin_role), so a session that
// stops at the password can do nothing; enrolment happens on the first sign-in.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { SignedInAdmin } from '@/mocks/repositories';
import type { AdminRole, AdminSession, AdminUser, CountryMetrics } from '@/mocks/types';

import { waitingCount } from '../waitingCounts';
import { SupabaseAdminRepo, lastTotpMs, money, parseRoles, primaryRole } from './base';
import { mapSupabaseError } from './errors';
import { SupabaseGateway } from './gateway';
import { admitStaff } from './staffDoor';

/** Shown once, at enrolment: the QR code as an SVG data URI, and the secret for manual entry. */
export interface TotpEnrolment {
  qrCode: string;
  secret: string;
}

export class SupabaseSessionRepository extends SupabaseAdminRepo {
  private pendingFactorId: string | null = null;

  async signIn(
    email: string,
    password: string,
    captchaToken?: string,
  ): Promise<{ mfaRequired: true; enrolment?: TotpEnrolment }> {
    const { error } = await this.gw.auth.signInWithPassword({
      email: email.trim(),
      password,
      ...(captchaToken ? { options: { captchaToken } } : {}),
    });
    if (error) throw mapSupabaseError(error);

    // The claim is a hint (the server re-reads admin_users); it is enough to stop a
    // customer account at the door rather than after an enrolment it cannot use.
    const roles = parseRoles((await this.gw.claims())?.['admin_roles']);
    if (!(await admitStaff(this.gw.auth, roles))) throw new AppError(ErrorCodes.permissionDenied);

    const factors = await this.gw.auth.mfa.listFactors();
    if (factors.error) throw mapSupabaseError(factors.error);
    const verified = factors.data.totp.find((f) => f.status === 'verified');
    if (verified) {
      this.pendingFactorId = verified.id;
      return { mfaRequired: true };
    }

    // An abandoned enrolment blocks a new one with the same name; it was never usable.
    for (const factor of factors.data.all) {
      if (factor.factor_type === 'totp' && factor.status !== 'verified') {
        await this.gw.auth.mfa.unenroll({ factorId: factor.id });
      }
    }
    const enrolled = await this.gw.auth.mfa.enroll({
      factorType: 'totp',
      friendlyName: 'Suskii Admin',
    });
    if (enrolled.error) throw mapSupabaseError(enrolled.error);
    this.pendingFactorId = enrolled.data.id;
    return {
      mfaRequired: true,
      enrolment: { qrCode: enrolled.data.totp.qr_code, secret: enrolled.data.totp.secret },
    };
  }

  async verifyMfa(code: string): Promise<SignedInAdmin> {
    if (!/^\d{6}$/.test(code.trim())) throw new AppError(ErrorCodes.mfaInvalid);
    const factorId = this.pendingFactorId ?? (await this.anyTotpFactorId());
    if (!factorId) throw new AppError(ErrorCodes.invalidState);
    const { error } = await this.gw.auth.mfa.challengeAndVerify({ factorId, code: code.trim() });
    if (error) throw mapSupabaseError(error);
    this.pendingFactorId = null;
    const signedIn = await this.getSession();
    if (!signedIn) throw new AppError(ErrorCodes.unauthenticated);
    return signedIn;
  }

  /** The signed-in admin at aal2, or null (signed out, or the second factor not yet passed). */
  async getSession(): Promise<SignedInAdmin | null> {
    const {
      data: { session },
    } = await this.gw.auth.getSession();
    if (!session) return null;
    const aal = await this.gw.auth.mfa.getAuthenticatorAssuranceLevel();
    if (aal.error || aal.data?.currentLevel !== 'aal2') return null;
    const claimed = parseRoles((await this.gw.claims())?.['admin_roles']);
    if (claimed.length === 0) return null;

    const user = session.user;
    // admin_me is the server's own view (roles, country_scope); the claim is only a hint and
    // predates any change made since the token was issued.
    const me = await this.adminMe();
    const roles = me && me.roles.length > 0 ? me.roles : claimed;
    const profile = me?.displayName
      ? null
      : await this.gw
          .selectSingle('profiles', 'display_name', 'user_id', user.id)
          .catch(() => null);
    const displayName = me?.displayName ?? profile?.['display_name'];
    const lastTotp = lastTotpMs(aal.data.currentAuthenticationMethods);
    const admin: AdminUser = {
      id: user.id,
      name: typeof displayName === 'string' && displayName.trim() !== ''
        ? displayName
        : (user.email ?? user.id),
      email: user.email ?? '',
      role: primaryRole(roles),
      roles,
      // A super admin is never scoped, whatever the column holds.
      countryScope: roles.includes('super_admin') ? null : (me?.countryScope ?? null),
      mfaEnrolled: true,
      active: true,
      createdAt: new Date(user.created_at),
      lastSignInAt: user.last_sign_in_at ? new Date(user.last_sign_in_at) : undefined,
    };
    const adminSession: AdminSession = {
      adminId: user.id,
      expiresAt: new Date((session.expires_at ?? 0) * 1000),
      reauthenticatedAt: lastTotp > 0 ? new Date(lastTotp) : undefined,
    };
    return { admin, session: adminSession };
  }

  /** Step-up: verifies a fresh authenticator code, which renews the TOTP timestamp. */
  async reauth(_purpose: string, code?: string): Promise<AdminSession> {
    if (!code || !/^\d{6}$/.test(code.trim())) throw new AppError(ErrorCodes.mfaInvalid);
    const factorId = await this.anyTotpFactorId(true);
    if (!factorId) throw new AppError(ErrorCodes.mfaRequired);
    const { error } = await this.gw.auth.mfa.challengeAndVerify({ factorId, code: code.trim() });
    if (error) throw mapSupabaseError(error);
    const signedIn = await this.getSession();
    if (!signedIn) throw new AppError(ErrorCodes.sessionExpired);
    return signedIn.session;
  }

  /**
   * When this session last passed an authenticator code: the newest `totp` entry of the token's
   * `amr`, read from the stored token without a request. Epoch 0 when it has none; null when there
   * is no aal2 session to check.
   */
  async secondFactorAt(): Promise<Date | null> {
    const aal = await this.gw.auth.mfa.getAuthenticatorAssuranceLevel();
    if (aal.error || aal.data?.currentLevel !== 'aal2') return null;
    return new Date(lastTotpMs(aal.data.currentAuthenticationMethods));
  }

  /** `local` ends this browser's session only; the default ends every session of the account. */
  async signOut(scope: 'global' | 'local' = 'global'): Promise<void> {
    this.pendingFactorId = null;
    await this.gw.auth.signOut({ scope });
  }

  /** The demo persona switcher has no meaning against real accounts. */
  async switchPersona(_adminId: string): Promise<SignedInAdmin> {
    throw new AppError(ErrorCodes.featureUnavailable);
  }

  private async adminMe(): Promise<
    { roles: AdminRole[]; countryScope: string[] | null; displayName?: string } | null
  > {
    try {
      const row = (await this.gw.rpcRows('admin_me'))[0];
      if (!row) return null;
      const scope = row['country_scope'];
      const name = row['display_name'];
      return {
        roles: parseRoles(row['roles']),
        countryScope: Array.isArray(scope) ? scope.map((c) => String(c).trim()) : null,
        displayName: typeof name === 'string' && name.trim() !== '' ? name : undefined,
      };
    } catch {
      // A backend without admin_me yet: the claim's roles, no scope shown.
      return null;
    }
  }

  private async anyTotpFactorId(verifiedOnly = false): Promise<string | null> {
    const { data, error } = await this.gw.auth.mfa.listFactors();
    if (error) throw mapSupabaseError(error);
    const factor = verifiedOnly
      ? data.totp.find((f) => f.status === 'verified')
      : (data.totp.find((f) => f.status === 'verified') ??
        data.all.find((f) => f.factor_type === 'totp'));
    return factor?.id ?? null;
  }
}

export class SupabaseMetricsRepository extends SupabaseAdminRepo {
  async getOverview(): Promise<CountryMetrics[]> {
    const rows = await this.gw.rpcRows('admin_overview');
    return rows.map((row) => ({
      country: String(row['country_code']),
      currency: String(row['currency']),
      dau: Number(row['active_users'] ?? 0),
      activeJobs: Number(row['active_jobs'] ?? 0),
      offersPerRequest:
        row['offers_per_request'] === null ? 0 : SupabaseGateway.asDecimal(row['offers_per_request']),
      gmv: row['gmv_30d_minor'] === null ? undefined : money(row['gmv_30d_minor'], row['currency']),
      holdBalance:
        row['held_minor'] === null ? undefined : money(row['held_minor'], row['currency']),
      openDisputes: Number(row['open_disputes'] ?? 0),
      openSos: Number(row['open_sos'] ?? 0),
      ticketsWaiting: waitingCount(row['tickets_waiting']),
      kycWaiting: waitingCount(row['kyc_waiting']),
      withdrawalsWaiting: waitingCount(row['withdrawals_waiting']),
      payoutsByHandWaiting: waitingCount(row['payouts_by_hand_waiting']),
      exportsWaiting: waitingCount(row['exports_waiting']),
      reportsWaiting: waitingCount(row['reports_waiting']),
      meetReportsWaiting: waitingCount(row['meet_reports_waiting']),
      meetSelfiesWaiting: waitingCount(row['meet_selfies_waiting']),
      meetSelfiesOldestHours:
        typeof row['meet_selfies_oldest_hours'] === 'number'
          ? row['meet_selfies_oldest_hours']
          : undefined,
    }));
  }
}
