// AuthRepository over Supabase Auth (GoTrue) + the `profiles` row (own row
// only — RLS). Email and password are GoTrue's; Google and Apple are GoTrue's
// OAuth redirect flow (the provider must be enabled with the web client and
// its secret, supabase/deploy/write-remote-config.sh). Mirrors
// packages/suskii_data/lib/src/supabase/supabase_auth_repository.dart.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { AppUser, AuthState, SocialProvider } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { mapSupabaseError } from './errors';
import type { SupabaseGateway } from './gateway';
import { fetchMyProfile } from './userRepository';

const PENDING_COUNTRY_KEY = 'suskii.pendingCountry';

/** Sign-up metadata `private.handle_new_user` reads: the new profile's
 * country and language. An existing account ignores it. */
export interface SignUpOptions {
  countryCode?: string;
  language?: string;
}

function signUpMetadata(options?: SignUpOptions): Record<string, string> {
  const data: Record<string, string> = {};
  if (options?.countryCode) data['country_code'] = options.countryCode.toUpperCase();
  if (options?.language) data['language'] = options.language;
  return data;
}

export class SupabaseAuthRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /** Emits the current state immediately (INITIAL_SESSION), then on every
   * GoTrue auth event. */
  authStateChanges(onChange: (state: AuthState) => void): Unsubscribe {
    const {
      data: { subscription },
    } = this.gateway.auth.onAuthStateChange((event, session) => {
      if (!session || event === 'SIGNED_OUT') {
        onChange({ status: 'signed_out' });
        return;
      }
      void fetchMyProfile(this.gateway)
        .then((user) => this.applyPendingCountry(user).catch(() => user))
        .then((user) => onChange({ status: 'signed_in', user }))
        .catch(() => {
          // Profile unreadable (e.g. mid-signup before the row exists): the
          // session is real, the profile is not yet.
          onChange({ status: 'signed_in' });
        });
    });
    return () => subscription.unsubscribe();
  }

  /** The signed-in account's id, or null, at once and on every change. It comes
   * from this browser's own session, so nothing waits for the profile. */
  watchSession(onChange: (userId: string | null) => void): Unsubscribe {
    const {
      data: { subscription },
    } = this.gateway.auth.onAuthStateChange((_event, session) => onChange(session?.user.id ?? null));
    return () => subscription.unsubscribe();
  }

  /** A Google or Apple sign-up has no country yet: set the one chosen before
   * the redirect. It is kept until the account has a country, so a call that
   * fails is made again on the next page. */
  private async applyPendingCountry(user: AppUser): Promise<AppUser> {
    if (typeof window === 'undefined') return user;
    const pending = window.sessionStorage.getItem(PENDING_COUNTRY_KEY);
    if (!pending) return user;
    if (!user.countryCode) {
      await this.gateway.rpc('set_initial_country', { p_country_code: pending });
    }
    window.sessionStorage.removeItem(PENDING_COUNTRY_KEY);
    return user.countryCode ? user : fetchMyProfile(this.gateway);
  }

  /** Email and password (2026-12-01). A wrong password and an email with no
   * account are the same ERR_INVALID_CREDENTIALS, so nobody learns which. */
  async signInWithPassword(email: string, password: string, captchaToken?: string): Promise<AppUser> {
    try {
      const { error } = await this.gateway.auth.signInWithPassword({
        email: email.trim(),
        password,
        ...(captchaToken ? { options: { captchaToken } } : {}),
      });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
    return fetchMyProfile(this.gateway);
  }

  /** An email that already has an account completes normally, like a new one: nobody learns here
   * which emails have one, and the code page says what to do. GoTrue does that by itself (it
   * answers as usual and sends nothing) only while phone sign-ups need a code. They do not on our
   * projects, and there it says so. */
  async signUpWithPassword(
    email: string,
    password: string,
    options?: SignUpOptions,
    captchaToken?: string,
  ): Promise<void> {
    try {
      const { error } = await this.gateway.auth.signUp({
        email: email.trim(),
        password,
        options: { data: signUpMetadata(options), ...(captchaToken ? { captchaToken } : {}) },
      });
      if (error && error.code !== 'user_already_exists') throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  async confirmSignUp(email: string, code: string): Promise<AppUser> {
    try {
      const { error } = await this.gateway.auth.verifyOtp({ type: 'signup', email: email.trim(), token: code });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
    return fetchMyProfile(this.gateway);
  }

  async resendSignUpCode(email: string, captchaToken?: string): Promise<void> {
    try {
      const { error } = await this.gateway.auth.resend({
        type: 'signup',
        email: email.trim(),
        ...(captchaToken ? { options: { captchaToken } } : {}),
      });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /** Emails a six digit code whether or not the email has an account. It is
   * also how an account made by email code sets its first password. */
  async requestPasswordReset(email: string, captchaToken?: string): Promise<void> {
    try {
      const { error } = await this.gateway.auth.resetPasswordForEmail(
        email.trim(),
        captchaToken ? { captchaToken } : undefined,
      );
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  async verifyPasswordReset(email: string, code: string): Promise<AppUser> {
    try {
      const { error } = await this.gateway.auth.verifyOtp({ type: 'recovery', email: email.trim(), token: code });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
    return fetchMyProfile(this.gateway);
  }

  async updatePassword(password: string): Promise<void> {
    try {
      const { error } = await this.gateway.auth.updateUser({ password });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /** Leaves the page for Google or Apple; the session arrives when the
   * provider redirects back and supabase-js reads it from the URL. The
   * country waits in sessionStorage, because an OAuth sign-up carries no
   * metadata and the new profile has none until `set_initial_country`. */
  async signInWithProvider(
    provider: SocialProvider,
    options: { countryCode: string; redirectTo: string },
  ): Promise<void> {
    try {
      window.sessionStorage.setItem(PENDING_COUNTRY_KEY, options.countryCode);
      const { error } = await this.gateway.auth.signInWithOAuth({
        provider,
        options: { redirectTo: options.redirectTo },
      });
      if (error) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /** This browser only: signing out of the website leaves the person's other devices signed in.
   * The session leaves this browser before the server is told, so a request that fails on the way
   * has still signed them out here. */
  async signOut(): Promise<void> {
    try {
      const { error } = await this.gateway.auth.signOut({ scope: 'local' });
      if (error && (await this.gateway.currentAuthUserId()) !== undefined) throw error;
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  /** Mock-only demo hook; no backend equivalent. */
  switchPersona(_userId: string): AppUser {
    throw new AppError(ErrorCodes.featureUnavailable);
  }
}
