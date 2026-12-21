// UserRepository over Supabase: the caller's own `profiles` row (RLS-scoped)
// merged with the GoTrue identity for phone/email, and `set_active_mode` for
// the customer/provider switch — the server enforces provider KYC
// (ERR_PROVIDER_NOT_VERIFIED). Mirrors
// packages/suskii_data/lib/src/supabase/supabase_user_repository.dart.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { AppUser, ContactPhone, UserMode } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import { mapSupabaseError } from './errors';
import type { Row, SupabaseGateway } from './gateway';
import {
  appUserFromProfileRow,
  contactPhoneFromWire,
  profileRowColumns,
  userModeFromWire,
} from './mappers';

function isObject(value: unknown): value is Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/** The caller's own profile merged with the GoTrue identity (phone/email
 * live on the auth user, not on `profiles`). Shared with the auth repo. */
export async function fetchMyProfile(gateway: SupabaseGateway): Promise<AppUser> {
  const {
    data: { user: authUser },
  } = await gateway.auth.getUser();
  if (!authUser) throw new AppError(ErrorCodes.unauthenticated);
  const row = await gateway.selectSingle(
    'profiles',
    profileRowColumns,
    'user_id',
    authUser.id,
  );
  if (!row) throw new AppError(ErrorCodes.unauthenticated);
  return appUserFromProfileRow(row, {
    phoneE164: authUser.phone ?? undefined,
    email: authUser.email ?? undefined,
  });
}

export class SupabaseUserRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getProfile(): Promise<AppUser> {
    return fetchMyProfile(this.gateway);
  }

  /** Emits the current profile immediately, then on every profiles change. */
  watchProfile(onChange: (user: AppUser) => void): Unsubscribe {
    let active = true;
    const emit = async (): Promise<void> => {
      try {
        const user = await fetchMyProfile(this.gateway);
        if (active) onChange(user);
      } catch {
        // Signed out or profile not readable yet; the next event retries.
      }
    };
    void emit();
    let channelSub: Unsubscribe = () => {};
    void this.gateway.currentAuthUserId().then((userId) => {
      if (!active || !userId) return;
      channelSub = this.gateway.watchRows(
        'profiles',
        profileRowColumns,
        () => void emit(),
        { filterColumn: 'user_id', filterValue: userId, everyMs: 30_000 },
      );
    });
    return () => {
      active = false;
      channelSub();
    };
  }

  /** `display_name` is one of the columns the profiles UPDATE grant covers. */
  async updateDisplayName(displayName: string): Promise<AppUser> {
    const userId = await this.gateway.currentAuthUserId();
    if (!userId) throw new AppError(ErrorCodes.unauthenticated);
    const name = displayName.trim();
    if (name.length === 0 || name.length > 80) throw new AppError(ErrorCodes.invalidArgument);
    await this.gateway.updateRows('profiles', { display_name: name }, 'user_id', userId, 'user_id');
    return fetchMyProfile(this.gateway);
  }

  /** The first-run role screen (`select_initial_role`). Answered once; returns the profile. */
  async selectInitialRole(role: UserMode, idempotencyKey: string): Promise<AppUser> {
    try {
      await this.gateway.rpc('select_initial_role', {
        p_role: role,
        p_idempotency_key: idempotencyKey,
      });
    } catch (error) {
      throw mapSupabaseError(error);
    }
    return fetchMyProfile(this.gateway);
  }

  /**
   * Saves the caller's own phone number for Suskii's safety and support team
   * (`set_contact_phone`, OD-79): typed by the person, stored encrypted, never a way to sign in.
   * `phoneE164` is what mobileNumberToE164 made of the typed number. Replacing a number leaves it
   * unconfirmed. Throws AppError(ERR_INVALID_ARGUMENT) when the server does not take the number.
   */
  async setContactPhone(phoneE164: string, idempotencyKey: string): Promise<ContactPhone> {
    const result = await this.gateway.rpc('set_contact_phone', {
      p_phone: phoneE164,
      p_idempotency_key: idempotencyKey,
    });
    if (!isObject(result)) throw new AppError(ErrorCodes.unknown);
    return contactPhoneFromWire(result);
  }

  /** The caller's own number as the server shows it back, masked (`my_contact_phone`), or null
   * when none is on file. */
  async myContactPhone(): Promise<ContactPhone | null> {
    const result = await this.gateway.rpc('my_contact_phone');
    return isObject(result) ? contactPhoneFromWire(result) : null;
  }

  async setActiveMode(mode: UserMode, _idempotencyKey: string): Promise<UserMode> {
    // The RPC takes no idempotency key — the mode switch is naturally
    // idempotent (same input, same state).
    try {
      const result = await this.gateway.rpc('set_active_mode', { p_mode: mode });
      return userModeFromWire(result);
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }
}
