// Bootstrap, auth/persona, user and catalog repositories (customer scope).

import { CALLING_CODES } from '../../lib/contactPhone';
import { visitorCountry } from '../../lib/deviceCountry';
import { doesJob } from '../../lib/jobPeople';
import { syncServerClock } from '../../lib/serverClock';
import { bootstrapWithCountry } from '../../lib/supabase/bootstrapCountry';
import { Emitter, simulateContactPhoneInput, simulateMaskPhone } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import { kMockVoiceLanguages, type MockDatabase } from '../fixtures';
import type { MockBehavior } from '../behavior';
import {
  jobNeedsAttention,
  type AppBootstrap,
  type AppNotification,
  type AppUser,
  type AuthState,
  type ContactPhone,
  type CountryPack,
  type FoundAddress,
  type GeoPoint,
  type HomePlace,
  type NearbyProviders,
  type PriceBand,
  type PriceBandBasis,
  type PriceBandConfidence,
  type ServiceCategory,
  type SocialProvider,
  type Urgency,
  type UserMode,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';

/**
 * Switches a browser test leaves out of the bootstrap, as a backend that has not turned them on
 * does: `localStorage['suskii.mock.switchesOff'] = 'promos,referrals'` (or `trip_share`,
 * `concierge.text`, `concierge.voice`). The mock has no console to turn a switch off from.
 */
function switchesOff(): string[] {
  if (typeof window === 'undefined') return [];
  try {
    const raw = window.localStorage.getItem('suskii.mock.switchesOff') ?? '';
    return raw.split(',').map((name) => name.trim()).filter((name) => name !== '');
  } catch {
    return [];
  }
}

export class MockBootstrapRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  async getBootstrap(): Promise<AppBootstrap> {
    await this.gate();
    const user = this.isVisitor ? undefined : this.db.users[this.behavior.currentUserId];
    const open = Object.values(this.db.countryPacks).filter((p) => p.status !== 'disabled');
    const start = await bootstrapWithCountry(async (named) => {
      const code = user?.countryCode ?? named;
      return {
        countries: open.map((p) => ({ code: p.countryCode, status: p.status })),
        country_pack: open.find((p) => p.countryCode === code),
        user: user && { country_code: user.countryCode },
      };
    }, visitorCountry());
    if (start === null) throw new AppError(ErrorCodes.countryDisabled);
    // The simulated server clock: device time plus the configured skew.
    syncServerClock(new Date(Date.now() + this.behavior.serverClockSkewMs));
    const activeJob = Object.values(this.db.requests).find(
      (r) =>
        (r.customerId === user?.id || doesJob(r, user?.id)) &&
        jobNeedsAttention(r.status),
    );
    const featureFlags: Record<string, boolean> = {
      inAppCalls: true,
      scheduledErrands: true,
      // These are the ones the website reads (lib/featureSwitches.ts), by the server's own keys.
      'concierge.text': true,
      'concierge.voice': true,
      referrals: true,
      promos: true,
      // A real server does not send this one, so it is off there; the mock makes a link, so here
      // the button has one to show.
      trip_share: true,
      'kyc.id_details': this.behavior.idDetailsAsked,
    };
    for (const name of switchesOff()) delete featureFlags[name];
    return {
      user,
      countryPack: start.payload['country_pack'] as CountryPack,
      openCountries: open.map((p) => p.countryCode),
      closedCountry: start.closedCountry,
      featureFlags,
      voiceLanguages: { ...kMockVoiceLanguages },
      minSupportedAppVersion: '0.1.0',
      // The seeded remote config's default.
      floatAutoApproveHours: 24,
      floatTopUpMaxBps: 10000,
      serverTime: this.now(),
      accountDeletionScheduledFor: user ? this.db.accountDeletions[user.id] : undefined,
      unreadNotifications: this.db.notifications.filter((n) => !n.read).length,
      activeJobBanner:
        activeJob == null
          ? undefined
          : {
              jobId: activeJob.id,
              status: activeJob.status,
              otherPartyName: activeJob.providerId
                ? (this.db.providers[activeJob.providerId]?.displayName ??
                  'Provider')
                : 'Suskii',
              categoryLabelKey: (
                this.db.categories.find((c) => c.id === activeJob.categoryId) ??
                this.db.categories[this.db.categories.length - 1]
              ).labelKey,
              agreedPrice: activeJob.agreedPrice,
            },
    };
  }

  watchNotifications(onChange: (notification: AppNotification) => void): Unsubscribe {
    return this.db.notificationEvents.subscribe(onChange);
  }
}

export class MockAuthRepository extends MockRepo {
  private readonly stateEvents = new Emitter<AuthState>();
  private state: AuthState = { status: 'signed_out' };

  /** Emits the current state immediately, then every change. */
  authStateChanges(onChange: (state: AuthState) => void): Unsubscribe {
    onChange(this.state);
    return this.stateEvents.subscribe(onChange);
  }

  /** The signed-in user's id, or null, at once and on every change. */
  watchSession(onChange: (userId: string | null) => void): Unsubscribe {
    return this.authStateChanges((state) =>
      onChange(state.status === 'signed_in' ? (state.user?.id ?? null) : null),
    );
  }

  private setState(state: AuthState): void {
    this.state = state;
    this.db.signedIn = state.status === 'signed_in';
    this.stateEvents.emit(state);
  }

  /** Passwords set in this session, by email. An email without one signs the
   * demo user in with any password of 8 or more characters. */
  private readonly passwords = new Map<string, string>();
  /** Signed up and not confirmed yet: when the last code went out. One email a minute, as on the
   * server. */
  private readonly unconfirmed = new Map<string, number>();
  /** The country a sign up sent, which the new account gets. */
  private readonly signUpCountries = new Map<string, string>();
  private resetEmail: string | undefined;

  private static strong(password: string): boolean {
    return password.length >= 8 && /[A-Za-z]/.test(password) && /[0-9]/.test(password);
  }

  private signInAs(email: string): AppUser {
    const user = this.persona;
    const updated: AppUser = {
      ...user,
      email: user.email ?? email,
      countryCode: this.signUpCountries.get(email) ?? user.countryCode,
    };
    this.db.users[user.id] = updated;
    this.setState({ status: 'signed_in', user: updated });
    return updated;
  }

  async signInWithPassword(email: string, password: string, _captchaToken?: string): Promise<AppUser> {
    await this.gate();
    const key = email.trim().toLowerCase();
    const known = this.passwords.get(key);
    if (password.length < 8 || (known !== undefined && known !== password)) {
      throw new AppError(ErrorCodes.invalidCredentials);
    }
    if (this.unconfirmed.has(key)) throw new AppError(ErrorCodes.emailNotConfirmed);
    return this.signInAs(key);
  }

  async signUpWithPassword(
    email: string,
    password: string,
    options?: { countryCode?: string; language?: string },
    _captchaToken?: string,
  ): Promise<void> {
    await this.gate();
    if (!MockAuthRepository.strong(password)) throw new AppError(ErrorCodes.weakPassword);
    const key = email.trim().toLowerCase();
    if (this.passwords.has(key)) return;
    this.passwords.set(key, password);
    if (options?.countryCode) this.signUpCountries.set(key, options.countryCode);
    this.unconfirmed.set(key, Date.now());
  }

  async confirmSignUp(email: string, code: string): Promise<AppUser> {
    await this.gate();
    if (!/^\d{6}$/.test(code)) throw new AppError(ErrorCodes.otpInvalid);
    const key = email.trim().toLowerCase();
    this.unconfirmed.delete(key);
    return this.signInAs(key);
  }

  async resendSignUpCode(email: string, _captchaToken?: string): Promise<void> {
    await this.gate();
    const key = email.trim().toLowerCase();
    const sentAt = this.unconfirmed.get(key);
    if (sentAt === undefined) return;
    if (Date.now() - sentAt < 60_000) throw new AppError(ErrorCodes.otpRateLimited);
    this.unconfirmed.set(key, Date.now());
  }

  async requestPasswordReset(_email: string, _captchaToken?: string): Promise<void> {
    await this.gate();
  }

  async verifyPasswordReset(email: string, code: string): Promise<AppUser> {
    await this.gate();
    if (!/^\d{6}$/.test(code)) throw new AppError(ErrorCodes.otpInvalid);
    this.resetEmail = email.trim().toLowerCase();
    this.unconfirmed.delete(this.resetEmail);
    return this.signInAs(this.resetEmail);
  }

  async updatePassword(password: string): Promise<void> {
    await this.gate();
    if (!MockAuthRepository.strong(password)) throw new AppError(ErrorCodes.weakPassword);
    const email = this.resetEmail ?? (this.state.status === 'signed_in' ? this.state.user?.email : undefined);
    if (!email) return;
    if (this.passwords.get(email.toLowerCase()) === password) throw new AppError(ErrorCodes.samePassword);
    this.passwords.set(email.toLowerCase(), password);
  }

  /** The mock has no provider to leave for: it signs the demo user in. */
  async signInWithProvider(
    _provider: SocialProvider,
    options: { countryCode: string; redirectTo: string },
  ): Promise<void> {
    await this.gate();
    const user = this.persona;
    const updated: AppUser = user.countryCode ? user : { ...user, countryCode: options.countryCode };
    this.db.users[user.id] = updated;
    this.setState({ status: 'signed_in', user: updated });
  }

  async signOut(): Promise<void> {
    await this.gate();
    this.setState({ status: 'signed_out' });
  }

  /**
   * Mock-only demo hook: switch the signed-in persona (`user-ada` verified,
   * `user-chidi` unverified). No real backend equivalent.
   */
  switchPersona(userId: string): AppUser {
    const user = this.db.users[userId];
    if (!user) throw new AppError(ErrorCodes.unknown);
    this.behavior.currentUserId = userId;
    this.setState({ status: 'signed_in', user });
    return user;
  }
}

export class MockUserRepository extends MockRepo {
  private readonly profileEvents = new Emitter<AppUser>();

  async getProfile(): Promise<AppUser> {
    await this.gate();
    if (this.behavior.profileUnread) throw new AppError(ErrorCodes.network);
    return this.currentUser;
  }

  watchProfile(onChange: (user: AppUser) => void): Unsubscribe {
    onChange(this.currentUser);
    return this.profileEvents.subscribe(onChange);
  }

  async updateDisplayName(displayName: string): Promise<AppUser> {
    await this.gate();
    const name = displayName.trim();
    if (name.length === 0 || name.length > 80) throw new AppError(ErrorCodes.invalidArgument);
    const updated: AppUser = { ...this.currentUser, displayName: name };
    this.db.users[updated.id] = updated;
    this.profileEvents.emit(updated);
    return updated;
  }

  /** Answered once, like `select_initial_role`: a second answer changes nothing. */
  async selectInitialRole(role: UserMode, idempotencyKey: string): Promise<AppUser> {
    await this.gate();
    return this.idempotent('selectInitialRole', idempotencyKey, role, () => {
      const user = this.currentUser;
      if (user.roleSelected !== false) return user;
      const updated: AppUser = { ...user, roleSelected: true, signupRole: role };
      this.db.users[user.id] = updated;
      this.profileEvents.emit(updated);
      return updated;
    });
  }

  /**
   * Like `set_contact_phone`: E.164, or a national number with its one trunk 0 completed with the
   * calling code of the account's country. The same number keeps its confirmation; another one
   * starts unconfirmed.
   */
  async setContactPhone(phoneE164: string, idempotencyKey: string): Promise<ContactPhone> {
    await this.gate();
    const user = this.currentUser;
    const e164 = simulateContactPhoneInput(phoneE164, CALLING_CODES[user.countryCode]);
    if (e164 === null) throw new AppError(ErrorCodes.invalidArgument);
    // Keyed on the number, as the server's claim is on its blind index.
    return this.idempotent('setContactPhone', idempotencyKey, e164, () => {
      const previous = this.db.contactPhones[user.id];
      const phone: ContactPhone = {
        masked: simulateMaskPhone(e164),
        // A confirmation belongs to the number it confirmed.
        verified: previous !== undefined && previous.e164 === e164 && previous.phone.verified,
        setAt: this.now(),
      };
      this.db.contactPhones[user.id] = { e164, phone };
      const updated: AppUser = { ...this.currentUser, hasContactPhone: true };
      this.db.users[user.id] = updated;
      this.profileEvents.emit(updated);
      return phone;
    });
  }

  /** The caller's own number, masked, or null when none is on file (`my_contact_phone`). */
  async myContactPhone(): Promise<ContactPhone | null> {
    await this.gate();
    return this.db.contactPhones[this.currentUser.id]?.phone ?? null;
  }

  /** Throws ERR_PROVIDER_NOT_VERIFIED when switching without provider KYC. */
  async setActiveMode(mode: UserMode, idempotencyKey: string): Promise<UserMode> {
    await this.gate();
    return this.idempotent('setActiveMode', idempotencyKey, mode, () => {
      const user = this.currentUser;
      if (mode === 'provider' && user.providerVerification !== 'verified') {
        throw new AppError(ErrorCodes.providerNotVerified);
      }
      const updated: AppUser = { ...user, activeMode: mode };
      this.db.users[user.id] = updated;
      this.profileEvents.emit(updated);
      return mode;
    });
  }
}

/** Simulated price-intelligence bands (minor units, NGN scale). */
const PRICE_BANDS: Record<
  string,
  [number, number, number, number, PriceBandConfidence]
> = {
  errands_delivery: [150000, 300000, 500000, 214, 'high'],
  shopping: [250000, 500000, 900000, 187, 'high'],
  cleaning_laundry: [1500000, 2500000, 4000000, 96, 'medium'],
  moving: [4000000, 7500000, 12000000, 61, 'medium'],
  food_pickup: [100000, 200000, 350000, 243, 'high'],
  document_delivery: [200000, 400000, 650000, 74, 'medium'],
};

export class MockCatalogRepository extends MockRepo {
  async getCategories(): Promise<ServiceCategory[]> {
    await this.gate();
    return [...this.db.categories];
  }

  async getCountryPack(countryCode: string): Promise<CountryPack> {
    await this.gate();
    const pack = this.db.countryPacks[countryCode.toUpperCase()];
    if (!pack) throw new AppError(ErrorCodes.countryNotSupported);
    return pack;
  }

  /** A stand-in for `nearby_providers`: a count and two blurred areas around
   * the point, in the server's shape. Never a provider position. */
  async getNearbyProviders(options: { at: GeoPoint; categoryId?: string }): Promise<NearbyProviders> {
    await this.gate();
    const lat = Math.floor(options.at.latitude * 100) / 100;
    const lng = Math.floor(options.at.longitude * 100) / 100;
    return {
      total: 7,
      radiusMeters: 5000,
      areas: [
        { center: { latitude: lat + 0.015, longitude: lng + 0.005 }, providers: 4 },
        { center: { latitude: lat - 0.005, longitude: lng - 0.015 }, providers: 3 },
      ],
    };
  }

  /**
   * Server-computed P25/P50/P75 band for a category — advisory only, never
   * used to set prices (ai-design §9). Nullable per the contract: no row
   * means no basis for a hint. The mock always has a band.
   */
  async getPriceBand(options: {
    categoryId: string;
    urgency?: Urgency;
    cityId?: string;
  }): Promise<PriceBand | null> {
    await this.gate();
    const currency =
      this.db.countryPacks[this.currentUser.countryCode]?.currencyCode ?? 'NGN';
    const band = PRICE_BANDS[options.categoryId];
    const [p25, p50, p75, sampleSize, confidence] = band ?? [
      200000, 450000, 800000, 12, 'low' as PriceBandConfidence,
    ];
    const basis: PriceBandBasis = band ? 'history' : 'rules';
    return {
      p25: { amountMinor: p25, currency },
      p50: { amountMinor: p50, currency },
      p75: { amountMinor: p75, currency },
      sampleSize,
      confidence,
      basis,
    };
  }
}

/** The home address in memory, and a geocoder that names one Lagos street (or
 * Kigali's centre) for any position. Mirrors MockPlacesRepository in Dart. */
export class MockPlacesRepository extends MockRepo {
  private readonly homes = new Map<string, HomePlace>([
    [
      'user-keza',
      { id: 'place-user-keza', label: '14 KN 3 Avenue, Kigali', point: { latitude: -1.9536, longitude: 30.0606 } },
    ],
  ]);
  geocodingAvailable = true;

  async getHomePlace(): Promise<HomePlace | null> {
    await this.gate();
    return this.homes.get(this.currentUser.id) ?? null;
  }

  async setHomePlace(label: string, point: GeoPoint, _idempotencyKey: string): Promise<HomePlace> {
    await this.gate();
    if (label.trim().length < 2) throw new AppError(ErrorCodes.invalidArgument);
    const me = this.currentUser.id;
    const place: HomePlace = { id: this.homes.get(me)?.id ?? `place-${me}`, label: label.trim(), point };
    this.homes.set(me, place);
    return place;
  }

  async reverseGeocode(point: GeoPoint, _language?: string): Promise<string | null> {
    await this.gate();
    if (!this.geocodingAvailable) throw new AppError(ErrorCodes.featureUnavailable);
    if (this.isVisitor) throw new AppError(ErrorCodes.unauthenticated);
    return point.latitude < 0 ? 'KN 3 Rd, Kigali' : '12 Admiralty Way, Lekki Phase 1, Lagos';
  }

  /** The app's mock knows the same few streets. */
  private readonly streets: Array<[country: string, typed: string, FoundAddress]> = [
    ['NG', 'admiralty way', { label: '12 Admiralty Way, Lekki Phase 1, Lagos', point: { latitude: 6.4459, longitude: 3.475 } }],
    ['NG', 'bourdillon', { label: '3 Bourdillon Road, Ikoyi, Lagos', point: { latitude: 6.45, longitude: 3.43 } }],
    ['NG', 'aminu kano', { label: 'Aminu Kano Crescent, Wuse 2, Abuja', point: { latitude: 9.077, longitude: 7.472 } }],
    ['RW', 'kn 3', { label: 'KN 3 Rd, Kigali', point: { latitude: -1.949, longitude: 30.06 } }],
  ];

  async searchAddress(
    address: string,
    { countryCode }: { countryCode: string; language?: string },
  ): Promise<FoundAddress | null> {
    await this.gate();
    if (!this.geocodingAvailable) throw new AppError(ErrorCodes.featureUnavailable);
    if (this.isVisitor) throw new AppError(ErrorCodes.unauthenticated);
    const typed = address.toLowerCase();
    return this.streets.find(([country, street]) => country === countryCode && typed.includes(street))?.[2] ?? null;
  }
}
