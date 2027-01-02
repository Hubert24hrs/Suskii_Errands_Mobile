// In-memory mock "database", seeded with realistic fixtures mirroring
// packages/suskii_data/lib/src/mock/fixtures.dart (customer scope). Covers
// the spec's required edge cases: expired offer, disputed job, draft,
// payment-pending TTL, unverified persona, empty lists.

import { referralShareLink } from '../lib/referralLink';
import { Emitter, simulateCustomerCharge, simulateJobEarnings, simulateMaskPhone } from './behavior';
import type { MockIdentityDocument } from './identityRules';
import type {
  AppNotification,
  AppUser,
  ChatMessage,
  ContactPhone,
  CountryPack,
  Dispute,
  DisputeEvidence,
  DisputeInfoRequest,
  DisputeRole,
  JobEarnings,
  JobRequest,
  JobStatus,
  NotificationPreferences,
  Offer,
  Payment,
  PayoutAccount,
  Promo,
  ProviderProfile,
  Rating,
  ReferralSummary,
  RequestBusinessDetailsInput,
  ServiceCategory,
  SosAlert,
  SupportTicket,
  TrustedContact,
  UserReport,
  VerificationSession,
  WalletSummary,
  WalletTransaction,
  EarningsGoal,
  OrgInvitation,
  OrgMember,
  Organization,
  Proof,
  ProviderKycProfile,
  Vehicle,
} from './types';

/**
 * Per-language voice-concierge availability for the mock backend. The
 * platform is English only for now.
 */
export const kMockVoiceLanguages: Record<string, boolean> = {
  en: true,
};

/** Job states a payment has been started in, so the commission is set. */
const PAYMENT_STARTED: ReadonlySet<JobStatus> = new Set<JobStatus>([
  'payment_pending',
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
  'completed_by_provider',
  'confirmed',
  'settlement_pending',
  'settled',
  'closed',
  'disputed',
  'refunded',
]);

function minutesFrom(base: number, minutes: number): Date {
  return new Date(base + minutes * 60_000);
}
function hoursFrom(base: number, hours: number): Date {
  return new Date(base + hours * 3_600_000);
}
function daysFrom(base: number, days: number): Date {
  return new Date(base + days * 86_400_000);
}

export class MockDatabase {
  /** Whether somebody is signed in; the auth repository says so, the others ask `isVisitor`. */
  signedIn = false;
  users: Record<string, AppUser> = {};
  providers: Record<string, ProviderProfile> = {};
  categories: ServiceCategory[] = [];
  countryPacks: Record<string, CountryPack> = {};
  requests: Record<string, JobRequest> = {};
  offers: Record<string, Offer[]> = {};
  chats: Record<string, ChatMessage[]> = {};
  wallets: Record<string, WalletSummary> = {};
  /** Payout accounts per user (archived ones stay, as history), and the
   * sealed numbers by account id (the server never reads them back). */
  payoutAccounts: Record<string, PayoutAccount[]> = {};
  payoutAccountNumbers: Record<string, string> = {};
  walletTransactions: Record<string, WalletTransaction[]> = {};
  referrals: Record<string, ReferralSummary> = {};
  /** Who invited whom: the new person's id to their friend's (`claim_referral_code`). */
  referredBy: Record<string, string> = {};
  notifications: AppNotification[] = [];
  /** Accounts scheduled for erasure, by user id. */
  accountDeletions: Record<string, Date> = {};

  /**
   * Each account's own phone number by user id (`set_contact_phone`, OD-79): the number itself,
   * which only the mock's server side reads, and what its owner is shown.
   */
  contactPhones: Record<string, { e164: string; phone: ContactPhone }> = {};

  /** Payments by id, plus the jobId → paymentId index (one payment per job). */
  payments: Record<string, Payment> = {};
  paymentByJob: Record<string, string> = {};

  /** The provider's side of each job (`get_job_earnings`), by job id:
   * snapshotted when the payment starts, as the server does on `jobs`. */
  jobEarnings: Record<string, JobEarnings> = {};

  /** Ratings per job (both directions live in one list). */
  ratings: Record<string, Rating[]> = {};

  /** Latest SOS alert per job. */
  sosAlerts: Record<string, SosAlert> = {};

  /** Disputes by job id (at most one per job). */
  disputes: Record<string, Dispute> = {};

  /** What each side filed, by dispute id; `by` is the filer's user id. */
  disputeEvidence: Record<string, { by: string; item: DisputeEvidence }[]> = {};

  /** A dispute officer's questions, by dispute id, each to one side. */
  disputeInfoRequests: Record<string, { party: DisputeRole; item: DisputeInfoRequest }[]> = {};

  /** Support tickets by id. */
  tickets: Record<string, SupportTicket> = {};

  /** Promo campaigns by code. */
  promos: Record<string, Promo> = {};

  /** Notification preferences by user id. */
  notificationPrefs: Record<string, NotificationPreferences> = {};

  /** Trusted contacts by user id (max 5 per user). */
  trustedContacts: Record<string, TrustedContact[]> = {};

  /** Customer facial-verification sessions, keyed by user id. */
  verificationSessions: Record<string, VerificationSession> = {};

  /**
   * When each job reached `confirmed` — drives the chat window (open for
   * 24h after confirmation unless a dispute is open).
   */
  jobConfirmedAt: Record<string, Date> = {};

  // Provider mode (the same signed-in person, switched to provider).
  /** A test may put any step in any state here, and the mock goes on from there. */
  kycProfiles: Record<string, ProviderKycProfile> = {};
  /** The ID number each account has on file, by user id. The kind stands on the profile's step as well,
   * which is all the person is ever shown. */
  identityDocuments: Record<string, MockIdentityDocument> = {};
  /** The file of each account's ID photo, by user id. No entry is a photo of a seeded profile, which
   * counts as having its file. Null is a photo step without a file, as the server has a few. */
  idPhotoFiles: Record<string, string | null> = {};
  /** How many ID forms each account sent on a UTC day that were taken, by `<user id> <day>`. */
  idFormsTaken: Record<string, number> = {};
  /** Every file that was uploaded, by its path. */
  readonly uploads = new Set<string>();
  proofs: Record<string, Proof[]> = {};
  earningsGoals: Record<string, EarningsGoal> = {};
  organizations: Record<string, Omit<Organization, 'myRole'>> = {};
  orgMembers: Record<string, OrgMember[]> = {};
  /** `public.request_business_details`: the errands placed for a business. */
  requestBusiness: Record<string, RequestBusinessDetailsInput> = {};
  /** Invitations waiting for each user. */
  orgInvitations: Record<string, OrgInvitation[]> = {};
  vehicles: Record<string, Vehicle[]> = {};
  /** `public.blocks`: the people each user blocked. A block counts for both of them. */
  blocks: Record<string, string[]> = {};
  /** `public.reports`: what people on an errand told staff about the other one. */
  userReports: (UserReport & { reporterId: string })[] = [];
  /** The handover PINs asked for or tried so far, by `<job>:<kind>`. */
  handoverPins: Record<string, { pin: string; shown: boolean; wrongTries: number }> = {};
  /** Org-accepted jobs awaiting dispatch, per organization. */
  orgAssignableJobs: Record<string, string[]> = {};

  // Event channels (stand-ins for the Dart broadcast StreamControllers).
  readonly notificationEvents = new Emitter<AppNotification>();
  readonly jobEvents = new Emitter<JobRequest>();
  readonly offerEvents = new Emitter<Offer>();
  readonly paymentEvents = new Emitter<Payment>();
  readonly sosEvents = new Emitter<SosAlert>();
  readonly disputeEvents = new Emitter<Dispute>();
  readonly supportEvents = new Emitter<SupportTicket>();
  readonly verificationEvents = new Emitter<VerificationSession | undefined>();
  readonly chatEvents = new Emitter<string>(); // emits the jobId whose chat changed

  constructor() {
    this.seed();
  }

  private seed(): void {
    const now = Date.now();

    this.users = {
      'user-ada': {
        id: 'user-ada',
        displayName: 'Adaeze Obi',
        phoneE164: '+2348012345678',
        email: 'ada@example.com',
        countryCode: 'NG',
        preferredLanguage: 'en',
        activeMode: 'customer',
        customerVerification: 'verified',
        providerVerification: 'verified',
        trustLevel: 'trusted',
        referralCode: 'ADAK7M2Q',
        createdAt: daysFrom(now, -120),
      },
      // Unverified persona for the verification-gating demos.
      'user-chidi': {
        id: 'user-chidi',
        displayName: 'Chidi Eze',
        phoneE164: '+2348098765432',
        countryCode: 'NG',
        preferredLanguage: 'en',
        activeMode: 'customer',
        signupRole: 'provider',
        customerVerification: 'unverified',
        providerVerification: 'unverified',
        trustLevel: 'new',
        createdAt: daysFrom(now, -2),
      },
      // A customer in Rwanda, whose francs have no smaller unit.
      'user-keza': {
        id: 'user-keza',
        displayName: 'Keza Uwase',
        phoneE164: '+250788123456',
        countryCode: 'RW',
        preferredLanguage: 'en',
        activeMode: 'customer',
        customerVerification: 'unverified',
        providerVerification: 'rejected',
        providerStatus: 'rejected',
        trustLevel: 'new',
        createdAt: daysFrom(now, -1),
      },
      // Wants to run errands, typed the number of the ID and left: the photo is missing.
      'user-ife': {
        id: 'user-ife',
        displayName: 'Ife Ajao',
        phoneE164: '+2348055512345',
        countryCode: 'NG',
        preferredLanguage: 'en',
        activeMode: 'customer',
        signupRole: 'provider',
        customerVerification: 'unverified',
        providerVerification: 'unverified',
        providerStatus: 'pending_verification',
        trustLevel: 'new',
        createdAt: daysFrom(now, -4),
      },
      // Works for SwiftErrands Ltd, and on his own.
      'provider-musa': {
        id: 'provider-musa',
        displayName: 'Musa Bello',
        countryCode: 'NG',
        preferredLanguage: 'en',
        activeMode: 'provider',
        customerVerification: 'verified',
        providerVerification: 'verified',
        trustLevel: 'verified',
        createdAt: daysFrom(now, -200),
      },
      // Just signed up: no phone number yet, and no errand or job.
      'user-bisi': {
        id: 'user-bisi',
        displayName: 'Bisi Ade',
        countryCode: 'NG',
        preferredLanguage: 'en',
        activeMode: 'customer',
        customerVerification: 'unverified',
        providerVerification: 'unverified',
        trustLevel: 'new',
        hasContactPhone: false,
        createdAt: new Date(now),
      },
    };

    // Seeded from the numbers the accounts once signed in with, confirmed by that sign-in's code,
    // as the OD-79 migration copies them.
    this.contactPhones = {};
    for (const user of Object.values(this.users)) {
      if (!user.phoneE164) continue;
      this.contactPhones[user.id] = {
        e164: user.phoneE164,
        phone: { masked: simulateMaskPhone(user.phoneE164), verified: true, setAt: user.createdAt },
      };
    }

    this.providers = {
      'provider-musa': {
        userId: 'provider-musa',
        displayName: 'Musa Bello',
        kind: 'individual',
        serviceCategoryIds: ['errands_delivery', 'food_pickup'],
        serviceAreaIds: ['lagos-lekki', 'lagos-vi'],
        rating: 4.7,
        completedJobs: 312,
        cancellationRate: 0.02,
        avgResponseTimeSeconds: 95,
        online: true,
        verificationStatus: 'verified',
        vehicleType: 'motorcycle',
      },
      'provider-ngozi': {
        userId: 'provider-ngozi',
        displayName: 'Ngozi Adeyemi',
        kind: 'individual',
        serviceCategoryIds: ['moving', 'shopping'],
        serviceAreaIds: ['lagos-lekki'],
        rating: 4.9,
        completedJobs: 540,
        cancellationRate: 0.01,
        avgResponseTimeSeconds: 60,
        online: true,
        verificationStatus: 'verified',
        vehicleType: 'van',
      },
      // Suspended provider — authors the expired offer on req-1.
      'provider-tunde': {
        userId: 'provider-tunde',
        displayName: 'Tunde Bakare',
        kind: 'individual',
        serviceCategoryIds: ['errands_delivery'],
        serviceAreaIds: ['lagos-ikeja'],
        // Nobody has rated him and he has finished nothing yet.
        rating: 0,
        completedJobs: 0,
        cancellationRate: 0,
        avgResponseTimeSeconds: 420,
        online: false,
        verificationStatus: 'suspended',
        vehicleType: 'bicycle',
      },
      'provider-swift': {
        userId: 'provider-swift',
        displayName: 'SwiftErrands Ltd',
        businessName: 'SwiftErrands Ltd',
        kind: 'business',
        serviceCategoryIds: ['errands_delivery', 'document_delivery'],
        serviceAreaIds: ['lagos-lekki', 'lagos-vi', 'lagos-ikoyi'],
        rating: 4.5,
        completedJobs: 1820,
        cancellationRate: 0.03,
        avgResponseTimeSeconds: 130,
        online: true,
        verificationStatus: 'verified',
        vehicleType: 'car',
      },
      'provider-kwame': {
        userId: 'provider-kwame',
        displayName: 'Kwame Asante',
        kind: 'individual',
        serviceCategoryIds: ['errands_delivery'],
        serviceAreaIds: ['accra-osu'],
        rating: 4.6,
        completedJobs: 210,
        cancellationRate: 0.04,
        avgResponseTimeSeconds: 110,
        online: true,
        verificationStatus: 'expired',
        vehicleType: 'motorcycle',
      },
    };

    const category = (id: string, labelKey: string, iconKey: string, allowsCustom = false): ServiceCategory => ({
      id,
      labelKey,
      iconKey,
      allowsCustom,
      offerTtlSeconds: 600,
      maxCounterRounds: 5,
    });
    this.categories = [
      { ...category('errands_delivery', 'catErrandsDelivery', 'package'), proofRequirements: { photo: 1 } },
      category('shopping', 'catShopping', 'cart'),
      category('cleaning_laundry', 'catCleaningLaundry', 'sparkles'),
      category('moving', 'catMoving', 'truck'),
      category('repairs', 'catRepairs', 'wrench'),
      category('personal_assistance', 'catPersonalAssistance', 'person'),
      category('document_delivery', 'catDocumentDelivery', 'document'),
      category('food_pickup', 'catFoodPickup', 'food'),
      category('transportation', 'catTransportation', 'car'),
      category('tech_business', 'catTechBusiness', 'laptop'),
      category('event_assistance', 'catEventAssistance', 'calendar'),
      category('mechanics', 'catMechanics', 'mechanic'),
      category('fashion_design', 'catFashionDesign', 'fashion'),
      category('beauty_hair', 'catBeautyHair', 'beauty'),
      category('plumbing', 'catPlumbing', 'plumbing'),
      category('electrical', 'catElectrical', 'electric'),
      category('carpentry', 'catCarpentry', 'carpentry'),
      category('catering', 'catCatering', 'catering'),
      category('photography', 'catPhotography', 'camera'),
      category('tutoring', 'catTutoring', 'school'),
      category('custom', 'catCustom', 'magic', true),
    ];

    this.countryPacks = {
      NG: {
        countryCode: 'NG',
        status: 'live',
        currencyCode: 'NGN',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Lagos', 'Abuja', 'Port Harcourt'],
        emergencyNumbers: [
          { labelKey: 'emergencyPolice', number: '112' },
          { labelKey: 'emergencyAmbulance', number: '112' },
        ],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        minWithdrawal: { amountMinor: 100000, currency: 'NGN' },
        // Never mobile money in Nigeria (owner, 2026-12-08).
        paymentMethods: ['card', 'bank_transfer', 'ussd'],
        // The ID kinds as supabase/seed/01_reference.sql names them.
        acceptedIdTypes: ['nin', 'passport', 'drivers_licence'],
        serviceAreas: [
          { code: 'abia', name: 'Abia' },
          { code: 'adamawa', name: 'Adamawa' },
          { code: 'akwa-ibom', name: 'Akwa Ibom' },
          { code: 'anambra', name: 'Anambra' },
          { code: 'bauchi', name: 'Bauchi' },
          { code: 'bayelsa', name: 'Bayelsa' },
          { code: 'benue', name: 'Benue' },
          { code: 'borno', name: 'Borno' },
          { code: 'cross-river', name: 'Cross River' },
          { code: 'delta', name: 'Delta' },
          { code: 'ebonyi', name: 'Ebonyi' },
          { code: 'edo', name: 'Edo' },
          { code: 'ekiti', name: 'Ekiti' },
          { code: 'enugu', name: 'Enugu' },
          { code: 'abuja', name: 'FCT (Abuja)' },
          { code: 'gombe', name: 'Gombe' },
          { code: 'imo', name: 'Imo' },
          { code: 'jigawa', name: 'Jigawa' },
          { code: 'kaduna', name: 'Kaduna' },
          { code: 'kano', name: 'Kano' },
          { code: 'katsina', name: 'Katsina' },
          { code: 'kebbi', name: 'Kebbi' },
          { code: 'kogi', name: 'Kogi' },
          { code: 'kwara', name: 'Kwara' },
          { code: 'lagos', name: 'Lagos' },
          { code: 'nasarawa', name: 'Nasarawa' },
          { code: 'niger', name: 'Niger' },
          { code: 'ogun', name: 'Ogun' },
          { code: 'ondo', name: 'Ondo' },
          { code: 'osun', name: 'Osun' },
          { code: 'oyo', name: 'Oyo' },
          { code: 'plateau', name: 'Plateau' },
          { code: 'rivers', name: 'Rivers' },
          { code: 'sokoto', name: 'Sokoto' },
          { code: 'taraba', name: 'Taraba' },
          { code: 'yobe', name: 'Yobe' },
          { code: 'zamfara', name: 'Zamfara' },
        ],
      },
      KE: {
        countryCode: 'KE',
        status: 'disabled',
        currencyCode: 'KES',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Nairobi'],
        emergencyNumbers: [{ labelKey: 'emergencyPolice', number: '999' }],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        minWithdrawal: { amountMinor: 20000, currency: 'KES' },
        acceptedIdTypes: ['national_id', 'passport'],
      },
      GH: {
        countryCode: 'GH',
        status: 'disabled',
        currencyCode: 'GHS',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Accra'],
        emergencyNumbers: [{ labelKey: 'emergencyPolice', number: '191' }],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        minWithdrawal: { amountMinor: 5000, currency: 'GHS' },
        acceptedIdTypes: ['ghana_card', 'passport'],
      },
      ZA: {
        countryCode: 'ZA',
        status: 'disabled',
        currencyCode: 'ZAR',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Johannesburg'],
        emergencyNumbers: [{ labelKey: 'emergencyPolice', number: '10111' }],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        acceptedIdTypes: ['sa_id', 'passport'],
      },
      UG: {
        countryCode: 'UG',
        status: 'disabled',
        currencyCode: 'UGX',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Kampala'],
        emergencyNumbers: [{ labelKey: 'emergencyPolice', number: '999' }],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        acceptedIdTypes: ['national_id', 'passport'],
      },
      RW: {
        countryCode: 'RW',
        status: 'live',
        currencyCode: 'RWF',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: ['Kigali'],
        emergencyNumbers: [
          { labelKey: 'emergencyGeneral', number: '112' },
          { labelKey: 'emergencyAmbulance', number: '912' },
        ],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        paymentMethods: ['card', 'mobile_money'],
        acceptedIdTypes: ['national_id', 'passport', 'drivers_licence', 'resident_id', 'refugee_id'],
        serviceAreas: [
          { code: 'gasabo', name: 'Gasabo (Kigali)' },
          { code: 'kicukiro', name: 'Kicukiro (Kigali)' },
          { code: 'nyarugenge', name: 'Nyarugenge (Kigali)' },
        ],
      },
      US: {
        countryCode: 'US',
        status: 'disabled',
        currencyCode: 'USD',
        supportedLanguages: ['en'],
        defaultLanguage: 'en',
        launchCities: [],
        emergencyNumbers: [{ labelKey: 'emergencyGeneral', number: '911' }],
        offerTtlSeconds: 600,
        maxNegotiationRounds: 5,
        minWithdrawal: { amountMinor: 1000, currency: 'USD' },
      },
    };

    const home: PlaceRefSeed = {
      label: 'Home, Admiralty Way',
      point: { latitude: 6.4311, longitude: 3.4359 },
    };

    this.requests = {
      // Collecting offers: one pending, one in round 3 of a negotiation, one expired.
      'req-1': {
        id: 'req-1',
        customerId: 'user-ada',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Buy groceries from Spar Lekki. The list is attached as a photo.',
        mediaPaths: ['mock://media/list1.jpg'],
        pickup: {
          label: 'Spar, Lekki Phase 1',
          point: { latitude: 6.4474, longitude: 3.4723 },
          landmarkNote: 'Opposite the roundabout, blue gate',
        },
        destination: { ...home },
        urgency: 'standard',
        status: 'negotiating',
        createdAt: minutesFrom(now, -12),
        preferredPrice: { amountMinor: 500000, currency: 'NGN' },
        itemFloat: { amountMinor: 1500000, currency: 'NGN' },
        expiresAt: hoursFrom(now, 4),
      },
      // In progress with handover PIN + chat + tracking.
      'req-2': {
        id: 'req-2',
        customerId: 'user-ada',
        categoryId: 'food_pickup',
        isCustomCategory: false,
        description: 'Pick up my order from Chicken Republic, Admiralty.',
        mediaPaths: [],
        pickup: {
          label: 'Chicken Republic, Admiralty Way',
          point: { latitude: 6.4281, longitude: 3.4219 },
        },
        destination: { ...home },
        urgency: 'urgent',
        status: 'in_progress',
        createdAt: minutesFrom(now, -40),
        agreedPrice: { amountMinor: 320000, currency: 'NGN' },
        providerId: 'provider-musa',
      },
      // Disputed (disp-1 is in review against it).
      'req-3': {
        id: 'req-3',
        customerId: 'user-ada',
        categoryId: 'document_delivery',
        isCustomCategory: false,
        description: 'Deliver signed documents to a law office on Ikoyi.',
        mediaPaths: [],
        pickup: { ...home },
        destination: {
          label: 'Law office, Bourdillon Rd, Ikoyi',
          point: { latitude: 6.4527, longitude: 3.432 },
        },
        urgency: 'standard',
        status: 'disputed',
        createdAt: hoursFrom(now, -27),
        agreedPrice: { amountMinor: 450000, currency: 'NGN' },
        providerId: 'provider-swift',
        declaredValue: { amountMinor: 5000000, currency: 'NGN' },
      },
      // Confirmed 2h ago — rateable, chat still inside the 24h window.
      'req-4': {
        id: 'req-4',
        customerId: 'user-ada',
        categoryId: 'cleaning_laundry',
        isCustomCategory: false,
        description: 'Deep clean a 2-bedroom apartment.',
        mediaPaths: [],
        pickup: { ...home },
        urgency: 'flexible',
        status: 'confirmed',
        createdAt: daysFrom(now, -6),
        agreedPrice: { amountMinor: 2500000, currency: 'NGN' },
        tip: { amountMinor: 200000, currency: 'NGN' },
        providerId: 'provider-ngozi',
      },
      // Draft (custom category, scheduled).
      'req-5': {
        id: 'req-5',
        customerId: 'user-ada',
        categoryId: 'custom',
        isCustomCategory: true,
        description: 'Help me queue for passport photos and print forms.',
        mediaPaths: [],
        pickup: { label: 'Ikoyi Passport Office' },
        urgency: 'standard',
        status: 'draft',
        createdAt: minutesFrom(now, -55),
        preferredPrice: { amountMinor: 700000, currency: 'NGN' },
        scheduledAt: hoursFrom(now, 26),
      },
      // Awaiting payment inside the 15-minute TTL.
      'req-6': {
        id: 'req-6',
        customerId: 'user-ada',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Collect a parcel from a vendor in Yaba.',
        mediaPaths: [],
        pickup: {
          label: 'Yaba market stall 14',
          point: { latitude: 6.5095, longitude: 3.3711 },
        },
        destination: { label: 'Home, Admiralty Way' },
        urgency: 'standard',
        status: 'payment_pending',
        createdAt: minutesFrom(now, -25),
        agreedPrice: { amountMinor: 400000, currency: 'NGN' },
        providerId: 'provider-swift',
        expiresAt: minutesFrom(now, 9),
      },
      // Freshly agreed — ready for the payment step.
      'req-7': {
        id: 'req-7',
        customerId: 'user-ada',
        categoryId: 'moving',
        isCustomCategory: false,
        description: 'Move a sofa from Lekki to Yaba.',
        mediaPaths: [],
        pickup: {
          label: 'Lekki Phase 1',
          point: { latitude: 6.4474, longitude: 3.4723 },
        },
        destination: {
          label: 'Yaba, near the market',
          point: { latitude: 6.5095, longitude: 3.3711 },
        },
        urgency: 'standard',
        status: 'agreed',
        createdAt: hoursFrom(now, -3),
        agreedPrice: { amountMinor: 750000, currency: 'NGN' },
        providerId: 'provider-ngozi',
      },
      // Paid and held — chat window just opened.
      'req-8': {
        id: 'req-8',
        customerId: 'user-ada',
        categoryId: 'personal_assistance',
        isCustomCategory: false,
        description: 'Wait for a furniture delivery and sign for it.',
        mediaPaths: [],
        pickup: { ...home },
        urgency: 'standard',
        status: 'paid_held',
        createdAt: hoursFrom(now, -2),
        agreedPrice: { amountMinor: 600000, currency: 'NGN' },
        providerId: 'provider-musa',
      },
      // Shopping with an item float: the provider has filed the receipt, waiting on the customer.
      'req-9': {
        id: 'req-9',
        customerId: 'user-ada',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Buy a week of groceries from Shoprite Lekki.',
        mediaPaths: [],
        pickup: {
          label: 'Shoprite, Lekki',
          point: { latitude: 6.4398, longitude: 3.4689 },
        },
        destination: { ...home },
        urgency: 'standard',
        status: 'in_progress',
        createdAt: hoursFrom(now, -3),
        agreedPrice: { amountMinor: 500000, currency: 'NGN' },
        itemFloat: { amountMinor: 2000000, currency: 'NGN' },
        providerId: 'provider-musa',
        floatReceipt: {
          spent: { amountMinor: 1750000, currency: 'NGN' },
          receiptPath: 'req-9/receipt-1.jpg',
        },
      },
      // The goods came to more than the float: the provider asks for the difference.
      'req-10': {
        id: 'req-10',
        customerId: 'user-ada',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Pick up a gas cylinder refill and two bags of rice.',
        mediaPaths: [],
        pickup: {
          label: 'Ajah market',
          point: { latitude: 6.4683, longitude: 3.5718 },
        },
        destination: { ...home },
        urgency: 'standard',
        status: 'in_progress',
        createdAt: hoursFrom(now, -4),
        agreedPrice: { amountMinor: 400000, currency: 'NGN' },
        itemFloat: { amountMinor: 1000000, currency: 'NGN' },
        providerId: 'provider-swift',
        floatTopUp: {
          id: 'topup-10',
          status: 'requested',
          float: { amountMinor: 1000000, currency: 'NGN' },
          spent: { amountMinor: 1250000, currency: 'NGN' },
          amount: { amountMinor: 250000, currency: 'NGN' },
          receiptPath: 'req-10/receipt-1.jpg',
          respondBy: hoursFrom(now, 20),
        },
      },
      // Marked done with its proof: confirming is what releases the money.
      'req-11': {
        id: 'req-11',
        customerId: 'user-ada',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Take a blender to the repair shop and bring the receipt.',
        mediaPaths: [],
        pickup: { ...home },
        destination: {
          label: 'Repair shop, Admiralty Mall',
          point: { latitude: 6.4358, longitude: 3.4471 },
        },
        urgency: 'standard',
        status: 'completed_by_provider',
        createdAt: hoursFrom(now, -5),
        agreedPrice: { amountMinor: 350000, currency: 'NGN' },
        providerId: 'provider-musa',
      },
    };
    this.proofs = {
      'req-11': [
        {
          id: 'proof-1',
          jobId: 'req-11',
          providerId: 'provider-musa',
          kind: 'photo',
          storagePath: 'req-11/proof-1.jpg',
          createdAt: minutesFrom(now, -20),
        },
        {
          id: 'proof-2',
          jobId: 'req-11',
          providerId: 'provider-musa',
          kind: 'receipt',
          storagePath: 'req-11/proof-2.pdf',
          createdAt: minutesFrom(now, -18),
        },
      ],
    };
    this.offers = {
      'req-1': [
        {
          id: 'offer-1a',
          requestId: 'req-1',
          providerId: 'provider-musa',
          providerName: 'Musa Bello',
          providerRating: 4.7,
          providerTrustLevel: 'verified',
          providerVerified: true,
          amount: { amountMinor: 650000, currency: 'NGN' },
          status: 'pending',
          round: 1,
          createdAt: minutesFrom(now, -8),
          message: 'I dey near Spar now, I fit do am quick.',
          distanceMeters: 900,
          expiresAt: minutesFrom(now, 9),
        },
        {
          id: 'offer-1b',
          requestId: 'req-1',
          providerId: 'provider-swift',
          providerName: 'SwiftErrands Ltd',
          providerRating: 4.5,
          providerTrustLevel: 'elite',
          providerVerified: true,
          amount: { amountMinor: 580000, currency: 'NGN' },
          // Round 3: Swift asked 6,200, the customer countered 5,500 (both
          // rows at the end, now `countered` history), and this is Swift's
          // answer, waiting on the customer.
          status: 'pending',
          round: 3,
          createdAt: minutesFrom(now, -5),
          distanceMeters: 2400,
          expiresAt: minutesFrom(now, 6),
        },
        {
          id: 'offer-1c',
          requestId: 'req-1',
          providerId: 'provider-tunde',
          providerName: 'Tunde Bakare',
          providerRating: 0,
          providerTrustLevel: 'new',
          amount: { amountMinor: 500000, currency: 'NGN' },
          status: 'expired',
          round: 1,
          createdAt: minutesFrom(now, -11),
          distanceMeters: 5100,
          expiresAt: minutesFrom(now, -1),
        },
        // History of offer-1b's thread, as the server keeps it: every answered
        // row stays, marked `countered`.
        {
          id: 'offer-1b-r1',
          requestId: 'req-1',
          providerId: 'provider-swift',
          providerName: 'SwiftErrands Ltd',
          providerRating: 4.5,
          providerTrustLevel: 'elite',
          providerVerified: true,
          amount: { amountMinor: 620000, currency: 'NGN' },
          status: 'countered',
          round: 1,
          createdAt: minutesFrom(now, -9),
          distanceMeters: 2400,
        },
        {
          id: 'offer-1b-r2',
          requestId: 'req-1',
          providerId: 'provider-swift',
          providerName: 'SwiftErrands Ltd',
          providerRating: 4.5,
          providerTrustLevel: 'elite',
          providerVerified: true,
          amount: { amountMinor: 550000, currency: 'NGN' },
          status: 'countered',
          authorSide: 'customer',
          round: 2,
          createdAt: minutesFrom(now, -7),
          distanceMeters: 2400,
        },
      ],
      // The offer by which Musa has this errand.
      'req-2': [
        {
          id: 'offer-2a',
          requestId: 'req-2',
          providerId: 'provider-musa',
          providerName: 'Musa Bello',
          providerRating: 4.7,
          providerTrustLevel: 'verified',
          providerVerified: true,
          amount: { amountMinor: 320000, currency: 'NGN' },
          status: 'accepted',
          round: 1,
          createdAt: minutesFrom(now, -38),
        },
      ],
    };

    // A held payment charged the price plus the service charge, as
    // `start_payment` does, with the lines kept on the payment. Goods money
    // (the item float) is charged with it.
    const charged = (jobId: string, priceMinor: number, floatMinor?: number) => {
      const charge = simulateCustomerCharge(
        { amountMinor: priceMinor, currency: 'NGN' },
        { goodsMoney: floatMinor === undefined ? undefined : { amountMinor: floatMinor, currency: 'NGN' } },
      );
      return { jobId, amount: charge.total, charge };
    };
    this.payments = {
      'pay-2': {
        id: 'pay-2',
        ...charged('req-2', 320000),
        method: 'card',
        status: 'held',
        createdAt: minutesFrom(now, -35),
        gatewayReference: 'FLW-MOCK-pay-2',
        paidAt: minutesFrom(now, -34),
      },
      'pay-3': {
        id: 'pay-3',
        ...charged('req-3', 450000),
        method: 'bank_transfer',
        status: 'held',
        createdAt: hoursFrom(now, -26),
        gatewayReference: 'FLW-MOCK-pay-3',
        paidAt: hoursFrom(now, -26),
      },
      'pay-4': {
        id: 'pay-4',
        ...charged('req-4', 2500000),
        method: 'card',
        status: 'held',
        createdAt: daysFrom(now, -6),
        gatewayReference: 'FLW-MOCK-pay-4',
        paidAt: daysFrom(now, -6),
      },
      'pay-8': {
        id: 'pay-8',
        ...charged('req-8', 600000),
        method: 'ussd',
        status: 'held',
        createdAt: hoursFrom(now, -1),
        gatewayReference: 'FLW-MOCK-pay-8',
        paidAt: hoursFrom(now, -1),
      },
      'pay-9': {
        id: 'pay-9',
        ...charged('req-9', 500000, 2000000),
        method: 'card',
        status: 'held',
        createdAt: hoursFrom(now, -2),
        gatewayReference: 'FLW-MOCK-pay-9',
        paidAt: hoursFrom(now, -2),
      },
      'pay-10': {
        id: 'pay-10',
        ...charged('req-10', 400000, 1000000),
        method: 'card',
        status: 'held',
        createdAt: hoursFrom(now, -3),
        gatewayReference: 'FLW-MOCK-pay-10',
        paidAt: hoursFrom(now, -3),
      },
      'pay-11': {
        id: 'pay-11',
        ...charged('req-11', 350000),
        method: 'card',
        status: 'held',
        createdAt: hoursFrom(now, -4),
        gatewayReference: 'FLW-MOCK-pay-11',
        paidAt: hoursFrom(now, -4),
      },
    };
    this.paymentByJob = {
      'req-2': 'pay-2',
      'req-3': 'pay-3',
      'req-4': 'pay-4',
      'req-8': 'pay-8',
      'req-9': 'pay-9',
      'req-10': 'pay-10',
      'req-11': 'pay-11',
    };

    this.jobConfirmedAt = { 'req-4': hoursFrom(now, -2) };

    this.chats = {
      'req-2': [
        {
          id: 'msg-1',
          jobId: 'req-2',
          senderId: 'user-ada',
          type: 'text',
          text: 'Please ask them to add extra pepper sauce.',
          createdAt: minutesFrom(now, -30),
          readAt: minutesFrom(now, -29),
        },
        {
          id: 'msg-2',
          jobId: 'req-2',
          senderId: 'provider-musa',
          type: 'text',
          text: 'Done. I don pick the order, I dey come now.',
          createdAt: minutesFrom(now, -12),
        },
        {
          id: 'msg-3',
          jobId: 'req-2',
          senderId: 'system',
          type: 'system',
          text: 'Provider is on the way',
          createdAt: minutesFrom(now, -12),
        },
      ],
      'req-8': [
        {
          id: 'msg-8-1',
          jobId: 'req-8',
          senderId: 'system',
          type: 'system',
          text: 'Payment confirmed. Chat is now open.',
          createdAt: hoursFrom(now, -1),
        },
      ],
      // A job the demo person does for somebody else (`job-p1`, below).
      'job-p1': [
        {
          id: 'msg-p1-1',
          jobId: 'job-p1',
          senderId: 'user-chidi',
          type: 'text',
          text: 'The gate is the blue one. Call me when you get there.',
          createdAt: minutesFrom(now, -40),
        },
      ],
    };

    this.wallets = {
      'user-ada': {
        available: { amountMinor: 1845000, currency: 'NGN' },
        pending: { amountMinor: 320000, currency: 'NGN' },
        lifetimeEarned: { amountMinor: 8420000, currency: 'NGN' },
      },
    };

    this.payoutAccounts = {
      'user-ada': [
        {
          id: 'pa-ada-1',
          countryCode: 'NG',
          rail: 'bank',
          institutionCode: '058',
          institutionName: 'GTBank',
          holderName: 'Adaeze Obi',
          accountMasked: '••••••6789',
          isDefault: true,
          verifiedAt: daysFrom(now, -40),
          nameCheck: 'matched',
          createdAt: daysFrom(now, -40),
        },
      ],
    };
    this.payoutAccountNumbers = { 'pa-ada-1': '0123456789' };

    this.walletTransactions = {
      'user-ada': [
        {
          id: 'txn-1',
          kind: 'payout',
          status: 'completed',
          amount: { amountMinor: 2175000, currency: 'NGN' },
          referenceId: 'req-4',
          descriptionKey: 'txnPayoutCleaning',
          createdAt: daysFrom(now, -5),
        },
        {
          id: 'txn-2',
          kind: 'tip',
          status: 'completed',
          amount: { amountMinor: 200000, currency: 'NGN' },
          referenceId: 'req-4',
          descriptionKey: 'txnTip',
          createdAt: daysFrom(now, -5),
        },
        {
          id: 'txn-3',
          kind: 'referral',
          status: 'completed',
          amount: { amountMinor: 54300, currency: 'NGN' },
          descriptionKey: 'txnReferral',
          createdAt: daysFrom(now, -3),
        },
        {
          id: 'txn-4',
          kind: 'refund',
          status: 'completed',
          amount: { amountMinor: 150000, currency: 'NGN' },
          descriptionKey: 'txnRefundItemFloat',
          createdAt: daysFrom(now, -2),
        },
      ],
      // A withdrawal staff refused, and a payment his bank turned away.
      'provider-musa': [
        {
          id: 'txn-m1',
          kind: 'payout',
          status: 'failed',
          amount: { amountMinor: 60000000, currency: 'NGN' },
          descriptionKey: 'txnWithdrawal',
          rejectionReasonKey: 'withdrawal_name_mismatch',
          createdAt: daysFrom(now, -1),
        },
        {
          id: 'txn-m2',
          kind: 'payout',
          status: 'failed',
          amount: { amountMinor: 1050000, currency: 'NGN' },
          descriptionKey: 'txnWithdrawal',
          createdAt: daysFrom(now, -3),
        },
        {
          id: 'txn-m3',
          kind: 'credit',
          status: 'completed',
          amount: { amountMinor: 1050000, currency: 'NGN' },
          descriptionKey: 'txnJobEarnings',
          createdAt: daysFrom(now, -4),
        },
      ],
    };

    this.referrals = {
      'user-ada': {
        code: 'ADAK7M2Q',
        shareLink: referralShareLink('ADAK7M2Q'),
        invitedCount: 14,
        activeReferrals: 5,
        earnedTotal: { amountMinor: 1245000, currency: 'NGN' },
        holding: { amountMinor: 105000, currency: 'NGN' },
        available: { amountMinor: 1140000, currency: 'NGN' },
        hasReferrer: false,
      },
    };

    this.promos = {
      WELCOME10: {
        code: 'WELCOME10',
        titleKey: 'promoWelcomeTitle',
        descriptionKey: 'promoWelcomeBody',
        percentOff: 10,
        maxDiscount: { amountMinor: 200000, currency: 'NGN' },
        expiresAt: daysFrom(now, 30),
        redeemed: false,
      },
      FESTIVE20: {
        code: 'FESTIVE20',
        titleKey: 'promoFestiveTitle',
        descriptionKey: 'promoFestiveBody',
        percentOff: 20,
        maxDiscount: { amountMinor: 500000, currency: 'NGN' },
        expiresAt: daysFrom(now, -10),
        redeemed: false,
      },
    };

    this.disputes = {
      'req-3': {
        id: 'disp-1',
        jobId: 'req-3',
        openedBy: 'user-ada',
        reasonKey: 'not_delivered',
        status: 'in_review',
        createdAt: hoursFrom(now, -2),
        slaDeadline: hoursFrom(now, 22),
        details: 'The documents never reached the law office.',
      },
      // Support put job-p3 under review when it stopped moving after payment, then withdrew the
      // review once it moved again; the job went on to close. Neither side opened it.
      'job-p3': {
        id: 'disp-2',
        jobId: 'job-p3',
        openedBy: 'staff-support-1',
        reasonKey: 'stalled_job',
        status: 'withdrawn',
        createdAt: hoursFrom(now, -20),
        slaDeadline: hoursFrom(now, 52),
        details: 'No progress on this paid job for two days.',
      },
    };
    this.disputeEvidence = {
      'disp-1': [
        {
          by: 'user-ada',
          item: {
            id: 'dev-1',
            kind: 'note',
            note: 'The receptionist says nothing arrived.',
            createdAt: hoursFrom(now, -2),
          },
        },
        {
          by: 'provider-swift',
          item: {
            id: 'dev-2',
            kind: 'photo',
            storagePath: 'disp-1/provider-swift/dev-2.jpg',
            createdAt: hoursFrom(now, -1),
          },
        },
      ],
    };
    this.disputeInfoRequests = {
      'disp-1': [
        {
          party: 'customer',
          item: {
            id: 'dir-1',
            message: 'Who did you speak to at the law office, and when?',
            dueAt: hoursFrom(now, 20),
            createdAt: hoursFrom(now, -1),
          },
        },
      ],
    };

    this.tickets = {
      'ticket-1': {
        id: 'ticket-1',
        subject: 'Where is my refund?',
        status: 'open',
        createdAt: hoursFrom(now, -5),
        messages: [
          {
            id: 'tmsg-1',
            body: 'My card was charged but the job was cancelled.',
            fromUser: true,
            aiTriage: false,
            createdAt: hoursFrom(now, -5),
          },
          {
            id: 'tmsg-2',
            body:
              'I can see a pending refund on your cancelled job. Refunds to ' +
              'cards take 3 to 5 business days. I have flagged this for a ' +
              'human agent to confirm.',
            fromUser: false,
            aiTriage: true,
            createdAt: minutesFrom(now, -295),
          },
        ],
      },
      'ticket-2': {
        id: 'ticket-2',
        subject: 'Receipt shows the wrong date',
        status: 'closed',
        createdAt: daysFrom(now, -9),
        messages: [
          {
            id: 'tmsg-3',
            body: 'The receipt for my last errand shows the wrong date.',
            fromUser: true,
            aiTriage: false,
            createdAt: daysFrom(now, -9),
          },
          {
            id: 'tmsg-4',
            body: 'Thank you for telling us. The date on your receipt is now right.',
            fromUser: false,
            aiTriage: false,
            createdAt: daysFrom(now, -8),
          },
        ],
      },
    };

    this.notificationPrefs = {};
    this.trustedContacts = {
      'user-ada': [
        { id: 'tc-1', name: 'Ngozi Obi', phoneE164: '+2347012345678' },
      ],
    };

    this.ratings = {};
    this.sosAlerts = {};

    this.notifications = [
      {
        id: 'ntf-1',
        kind: 'offer',
        title: 'New offer from Musa Bello',
        body: '₦6,500.00 for your shopping request',
        read: false,
        createdAt: minutesFrom(now, -8),
        deeplink: '/customer/requests/req-1/offers',
      },
      {
        id: 'ntf-2',
        kind: 'job',
        title: 'Provider on the way',
        body: 'Your food pickup is en route',
        read: true,
        createdAt: minutesFrom(now, -12),
        deeplink: '/customer/requests/req-2/track',
      },
    ];

    this.verificationSessions = {
      'user-ada': {
        id: 'vs-user-ada',
        kind: 'customer_facial',
        status: 'verified',
        updatedAt: daysFrom(now, -100),
      },
    };

    this.seedProviderSide(now);

    // The provider's side of every job whose payment has started.
    for (const job of Object.values(this.requests)) {
      if (!job.agreedPrice || !PAYMENT_STARTED.has(job.status)) continue;
      this.jobEarnings[job.id] = simulateJobEarnings(job.id, job.agreedPrice, { tip: job.tip });
    }
  }

  /**
   * Provider mode for the demo person (user-ada): open requests from another
   * customer for the feed, jobs assigned to her at three stages, her offers,
   * a KYC profile, tools data and a business invitation.
   */
  private seedProviderSide(now: number): void {
    const ngn = (amountMinor: number) => ({ amountMinor, currency: 'NGN' });
    this.providers['user-ada'] = {
      userId: 'user-ada',
      displayName: 'Adaeze Obi',
      kind: 'individual',
      serviceCategoryIds: ['errands_delivery', 'shopping'],
      serviceAreaIds: ['lagos'],
      rating: 4.8,
      completedJobs: 57,
      cancellationRate: 0.02,
      avgResponseTimeSeconds: 80,
      online: false,
      verificationStatus: 'verified',
      vehicleType: 'motorcycle',
    };

    const feed: Record<string, JobRequest> = {
      'req-feed-1': {
        id: 'req-feed-1',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Pick up a parcel from the GIG office and bring it to Surulere.',
        mediaPaths: [],
        pickup: { label: 'Yaba', point: { latitude: 6.509, longitude: 3.371 } },
        destination: { label: '', point: { latitude: 6.5, longitude: 3.354 } },
        urgency: 'standard',
        status: 'published',
        createdAt: minutesFrom(now, -6),
        preferredPrice: ngn(350000),
      },
      'req-feed-2': {
        id: 'req-feed-2',
        customerId: 'user-chidi',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Buy a carton of noodles and two crates of eggs from Shoprite.',
        mediaPaths: ['user-chidi/list.jpg'],
        pickup: { label: 'Lekki Phase 1', point: { latitude: 6.448, longitude: 3.472 } },
        urgency: 'urgent',
        status: 'published',
        createdAt: minutesFrom(now, -14),
        scheduledAt: hoursFrom(now, 26),
        preferredPrice: ngn(500000),
        itemFloat: ngn(2500000),
      },
      'req-feed-3': {
        id: 'req-feed-3',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Deliver a birthday cake to Ikeja GRA before 4pm.',
        mediaPaths: [],
        pickup: { label: 'Ikoyi', point: { latitude: 6.452, longitude: 3.436 } },
        destination: { label: '', point: { latitude: 6.58, longitude: 3.354 } },
        urgency: 'standard',
        status: 'offers_received',
        createdAt: minutesFrom(now, -20),
        preferredPrice: ngn(600000),
      },
    };
    const jobs: Record<string, JobRequest> = {
      // Paid and held, waiting for the provider to set off.
      'job-p1': {
        id: 'job-p1',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Collect documents from a law firm on Broad Street and deliver to Victoria Island.',
        mediaPaths: ['user-chidi/envelope.jpg'],
        pickup: {
          label: 'Broad Street, Lagos Island',
          point: { latitude: 6.4531, longitude: 3.3958 },
          landmarkNote: 'Third floor, ask for Mrs Okafor',
        },
        destination: { label: 'Adeola Odeku, Victoria Island', point: { latitude: 6.4302, longitude: 3.4187 } },
        urgency: 'standard',
        status: 'paid_held',
        createdAt: hoursFrom(now, -1),
        agreedPrice: ngn(450000),
        providerId: 'user-ada',
      },
      // Underway: arrived at pickup, the PIN starts the work.
      'job-p2': {
        id: 'job-p2',
        customerId: 'user-chidi',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Buy groceries from Spar Lekki, list attached.',
        mediaPaths: [],
        pickup: { label: 'Spar, Lekki Phase 1', point: { latitude: 6.4474, longitude: 3.4723 } },
        urgency: 'standard',
        status: 'arrived',
        createdAt: hoursFrom(now, -2),
        agreedPrice: ngn(500000),
        itemFloat: ngn(1500000),
        providerId: 'user-ada',
      },
      // Done and confirmed: history.
      'job-p3': {
        id: 'job-p3',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Return a laptop to a repair shop in Computer Village.',
        mediaPaths: [],
        pickup: { label: 'Surulere', point: { latitude: 6.5, longitude: 3.354 } },
        destination: { label: 'Computer Village, Ikeja', point: { latitude: 6.595, longitude: 3.342 } },
        urgency: 'standard',
        status: 'closed',
        createdAt: daysFrom(now, -3),
        agreedPrice: ngn(400000),
        providerId: 'user-ada',
      },
      // Won by a business, which gave it to one of its workers.
      'job-w1': {
        id: 'job-w1',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Take three boxes of samples to a shop in Balogun Market.',
        mediaPaths: [],
        pickup: { label: 'Allen Avenue, Ikeja', point: { latitude: 6.6018, longitude: 3.3515 } },
        destination: { label: 'Balogun Market, Lagos Island', point: { latitude: 6.4549, longitude: 3.3874 } },
        urgency: 'standard',
        status: 'assigned',
        createdAt: hoursFrom(now, -3),
        agreedPrice: ngn(700000),
        providerId: 'provider-swift',
        workerId: 'provider-musa',
      },
      // The same worker, already at it, with goods to buy.
      'job-w2': {
        id: 'job-w2',
        customerId: 'user-chidi',
        categoryId: 'errands_delivery',
        isCustomCategory: false,
        description: 'Buy printer paper in Computer Village and bring it to the front desk.',
        mediaPaths: [],
        pickup: { label: 'Computer Village, Ikeja', point: { latitude: 6.595, longitude: 3.342 } },
        urgency: 'standard',
        status: 'in_progress',
        createdAt: hoursFrom(now, -4),
        agreedPrice: ngn(600000),
        itemFloat: ngn(1200000),
        providerId: 'provider-swift',
        workerId: 'provider-musa',
      },
    };
    Object.assign(this.requests, feed, jobs);

    this.offers['req-feed-3'] = [
      {
        id: 'offer-p1',
        requestId: 'req-feed-3',
        providerId: 'user-ada',
        providerName: 'Adaeze Obi',
        providerRating: 4.8,
        providerTrustLevel: 'trusted',
        // The customer's counter to Adaeze's 6,500 (the row below): a new
        // pending row the customer wrote, so it is Adaeze's turn.
        amount: ngn(550000),
        status: 'pending',
        authorSide: 'customer',
        round: 2,
        createdAt: minutesFrom(now, -12),
        message: 'Can you do 5,500?',
        expiresAt: minutesFrom(now, 8),
      },
      {
        id: 'offer-p1-r1',
        requestId: 'req-feed-3',
        providerId: 'user-ada',
        providerName: 'Adaeze Obi',
        providerRating: 4.8,
        providerTrustLevel: 'trusted',
        amount: ngn(650000),
        status: 'countered',
        round: 1,
        createdAt: minutesFrom(now, -15),
      },
    ];

    const step = (kind: ProviderKycProfile['steps'][number]['kind'], status: ProviderKycProfile['steps'][number]['status']) => ({
      kind,
      status,
      required: kind === 'government_id' || kind === 'id_document_capture',
      attemptCount: status === 'not_started' ? 0 : 1,
      submittedAt: status === 'not_started' ? undefined : daysFrom(now, -40),
      reviewedAt: status === 'verified' ? daysFrom(now, -38) : undefined,
    });
    this.kycProfiles['user-ada'] = {
      userId: 'user-ada',
      kind: 'individual',
      serviceCategoryIds: ['errands_delivery', 'shopping'],
      // Two, as older versions of the app let people choose.
      serviceAreaIds: ['lagos', 'ogun'],
      vehicleType: 'motorcycle',
      overallStatus: 'verified',
      submittedForReviewAt: daysFrom(now, -40),
      steps: [
        { ...step('government_id', 'verified'), idType: 'nin' },
        step('id_document_capture', 'verified'),
        step('police_clearance', 'verified'),
        step('address', 'verified'),
        step('guarantor', 'verified'),
        step('payout_account', 'verified'),
        step('vehicle_documents', 'verified'),
        step('credentials', 'not_started'),
      ],
    };
    // Chidi has not started: the onboarding and KYC demos.
    this.kycProfiles['user-chidi'] = {
      userId: 'user-chidi',
      kind: 'individual',
      serviceCategoryIds: [],
      serviceAreaIds: [],
      overallStatus: 'not_started',
      steps: (
        [
          'government_id',
          'id_document_capture',
          'police_clearance',
          'address',
          'guarantor',
          'payout_account',
          'vehicle_documents',
          'credentials',
        ] as const
      ).map((kind) => step(kind, 'not_started')),
    };

    // Keza applied as a provider, and staff could not read the photo of the ID.
    this.kycProfiles['user-keza'] = {
      userId: 'user-keza',
      kind: 'individual',
      serviceCategoryIds: ['errands_delivery'],
      serviceAreaIds: ['kigali'],
      overallStatus: 'rejected',
      steps: [
        { ...step('government_id', 'in_progress'), idType: 'national_id' },
        { ...step('id_document_capture', 'rejected'), rejectionReasonKey: 'kycRejectDocUnreadable' },
      ],
    };
    this.kycProfiles['user-ife'] = {
      userId: 'user-ife',
      kind: 'individual',
      serviceCategoryIds: ['errands_delivery'],
      serviceAreaIds: ['lagos'],
      overallStatus: 'in_progress',
      steps: [
        { ...step('government_id', 'in_progress'), idType: 'nin' },
        step('id_document_capture', 'not_started'),
      ],
    };
    const idOf = (idType: string, number: string, country: string): MockIdentityDocument => ({
      idType,
      number,
      issuingCountry: country,
      issuingCountryGiven: false,
      accountCountry: country,
    });
    this.identityDocuments = {
      'user-ada': idOf('nin', '11111111111', 'NG'),
      'user-keza': idOf('national_id', '1199780012345678', 'RW'),
      'user-ife': idOf('nin', '33333333333', 'NG'),
    };

    this.earningsGoals['user-ada'] = { target: ngn(15000000), period: 'weekly', progress: ngn(9200000) };

    this.organizations['org-swift'] = {
      id: 'org-swift',
      name: 'SwiftErrands Ltd',
      ownerId: 'provider-swift',
      verificationStatus: 'verified',
      payoutAccountSet: true,
      memberCount: 3,
      activeVehicleCount: 2,
    };
    this.orgMembers['org-swift'] = [
      { userId: 'provider-swift', displayName: 'SwiftErrands Ltd', role: 'owner', verificationStatus: 'verified', jobsCompleted: 1820 },
      { userId: 'provider-musa', displayName: 'Musa Bello', role: 'worker', verificationStatus: 'verified', jobsCompleted: 312 },
      { userId: 'provider-tunde', displayName: 'Tunde Bakare', role: 'worker', verificationStatus: 'suspended', jobsCompleted: 0 },
    ];
    // The business `job-p1` is for.
    this.organizations['org-marina'] = {
      id: 'org-marina',
      name: 'Marina Supplies Ltd',
      ownerId: 'user-chidi',
      verificationStatus: 'unverified',
      payoutAccountSet: false,
      memberCount: 1,
      activeVehicleCount: 0,
    };
    this.orgMembers['org-marina'] = [
      { userId: 'user-chidi', displayName: 'Chidi Eze', role: 'owner', verificationStatus: 'unverified', jobsCompleted: 0 },
    ];
    this.requestBusiness['job-p1'] = {
      requestId: 'job-p1',
      organizationId: 'org-marina',
      poReference: 'PO-1182',
      costCenter: 'Legal',
      onsiteContactName: 'Mrs Okafor',
      onsiteContactPhone: '+2347012345678',
    };
    this.vehicles['org-swift'] = [
      { id: 'veh-1', organizationId: 'org-swift', type: 'motorcycle', plate: 'LND •••• 4KJ', assignedWorkerId: 'provider-musa', documentExpiry: daysFrom(now, 120) },
      { id: 'veh-2', organizationId: 'org-swift', type: 'car', plate: 'KJA •••• 7AB', documentExpiry: daysFrom(now, 20) },
    ];
    this.orgInvitations['user-ada'] = [
      { organizationId: 'org-swift', organizationName: 'SwiftErrands Ltd', role: 'worker', invitedAt: hoursFrom(now, -5) },
    ];
  }
}

/** Seed helper type: a PlaceRef literal before it is fully formed. */
interface PlaceRefSeed {
  label: string;
  point?: { latitude: number; longitude: number };
  landmarkNote?: string;
}

/** Fresh, independently-seeded database (tests and demo resets). */
export function createMockDatabase(): MockDatabase {
  return new MockDatabase();
}

/** The shared instance the mock repositories serve. */
export const db = createMockDatabase();
