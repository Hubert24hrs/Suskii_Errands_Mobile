// Repository seam for the web customer app. Every screen imports
// repositories from here, never from '@/mocks/repositories' directly.
//
// The mock layer stays the default; a repository switches to its
// Supabase-backed implementation when the env config is present
// (NEXT_PUBLIC_SUPABASE_URL + NEXT_PUBLIC_SUPABASE_ANON_KEY). Slices wire
// one surface at a time — re-export order below mirrors
// packages/suskii_data/lib/suskii_data.dart's growth.

import {
  bootstrapRepository as mockBootstrapRepository,
  catalogRepository as mockCatalogRepository,
  chatRepository as mockChatRepository,
  conciergeRepository as mockConciergeRepository,
  disputeRepository as mockDisputeRepository,
  jobProgressRepository as mockJobProgressRepository,
  itemFloatRepository as mockItemFloatRepository,
  offerRepository as mockOfferRepository,
  paymentRepository as mockPaymentRepository,
  promoRepository as mockPromoRepository,
  ratingRepository as mockRatingRepository,
  referralRepository as mockReferralRepository,
  requestRepository as mockRequestRepository,
  safetyRepository as mockSafetyRepository,
  settingsRepository as mockSettingsRepository,
  supportRepository as mockSupportRepository,
  trackingRepository as mockTrackingRepository,
  verificationRepository as mockVerificationRepository,
  meetupRepository as mockMeetupRepository,
  meetAccessRepository as mockMeetAccessRepository,
  meetProfileRepository as mockMeetProfileRepository,
  meetSafetyRepository as mockMeetSafetyRepository,
  meetSubscriptionRepository as mockMeetSubscriptionRepository,
  walletRepository as mockWalletRepository,
  payoutAccountRepository as mockPayoutAccountRepository,
  authRepository as mockAuthRepository,
  placesRepository as mockPlacesRepository,
  userRepository as mockUserRepository,
  providerRepository as mockProviderRepository,
  providerJobRepository as mockProviderJobRepository,
  mediaUploadRepository as mockMediaUploadRepository,
  providerKycRepository as mockProviderKycRepository,
  providerToolsRepository as mockProviderToolsRepository,
  organizationRepository as mockOrganizationRepository,
  mockBehavior,
} from '@/mocks/repositories';

import { SupabaseAuthRepository } from './supabase/authRepository';
import { SupabaseBootstrapRepository } from './supabase/bootstrapRepository';
import { SupabaseCatalogRepository } from './supabase/catalogRepository';
import { SupabaseChatRepository } from './supabase/chatRepository';
import { SupabaseDisputeRepository } from './supabase/disputeRepository';
import { SupabaseGateway } from './supabase/gateway';
import { SupabaseItemFloatRepository } from './supabase/itemFloatRepository';
import { SupabaseJobProgressRepository } from './supabase/jobProgressRepository';
import { SupabaseMeetupRepository } from './supabase/meetupRepository';
import {
  SupabaseMeetAccessRepository,
  SupabaseMeetProfileRepository,
  SupabaseMeetSafetyRepository,
  SupabaseMeetSubscriptionRepository,
} from './supabase/meetV5Repositories';
import { SupabaseOfferRepository } from './supabase/offerRepository';
import { SupabasePlacesRepository } from './supabase/placesRepository';
import { SupabasePaymentRepository } from './supabase/paymentRepository';
import { SupabasePayoutAccountRepository } from './supabase/payoutAccountRepository';
import {
  SupabaseConciergeRepository,
  SupabasePromoRepository,
} from './supabase/unavailableRepositories';
import { SupabaseRatingRepository } from './supabase/ratingRepository';
import { SupabaseReferralRepository } from './supabase/referralRepository';
import { SupabaseRequestRepository } from './supabase/requestRepository';
import { SupabaseSafetyRepository } from './supabase/safetyRepository';
import { SupabaseSettingsRepository } from './supabase/settingsRepository';
import { SupabaseSupportRepository } from './supabase/supportRepository';
import { SupabaseTrackingRepository } from './supabase/trackingRepository';
import { SupabaseUserRepository } from './supabase/userRepository';
import { SupabaseVerificationRepository } from './supabase/verificationRepository';
import { SupabaseWalletRepository } from './supabase/walletRepository';
import {
  SupabaseMediaUploadRepository,
  SupabaseProviderJobRepository,
  SupabaseProviderRepository,
} from './supabase/providerRepository';
import { SupabaseProviderKycRepository } from './supabase/providerKycRepository';
import { SupabaseProviderToolsRepository } from './supabase/providerToolsRepository';
import { SupabaseOrganizationRepository } from './supabase/organizationRepository';

export { AppError, ErrorCodes, isAppError } from '@/mocks/errors';
export type { ErrorCode } from '@/mocks/errors';

/** Null unless the flavor provides Supabase env config. */
export const supabaseGateway = SupabaseGateway.fromEnv();

/** Whether a visitor must sign in for what is somebody's own: always on a real backend, which
 * refuses them; on the mock, where anybody may do anything, only when a test switches it on. */
export const visitorsSignIn = (): boolean => supabaseGateway !== null || mockBehavior.visitorsSignIn;

/** Whether a face can be checked. Nobody does that for Suskii yet, so with a real backend there is no such
 * check, and the mock, which says yes to anybody, does not stand in for one. */
export const faceCheckAvailable = supabaseGateway === null;

// Wired (W9.1): auth + user profile.
export const authRepository = supabaseGateway
  ? new SupabaseAuthRepository(supabaseGateway)
  : mockAuthRepository;
// The home address and reverse geocoding (2026-12-01).
export const placesRepository = supabaseGateway
  ? new SupabasePlacesRepository(supabaseGateway)
  : mockPlacesRepository;
export const userRepository = supabaseGateway
  ? new SupabaseUserRepository(supabaseGateway)
  : mockUserRepository;

// Wired (W9.3): bootstrap + catalog.
export const bootstrapRepository = supabaseGateway
  ? new SupabaseBootstrapRepository(supabaseGateway)
  : mockBootstrapRepository;
export const catalogRepository = supabaseGateway
  ? new SupabaseCatalogRepository(supabaseGateway)
  : mockCatalogRepository;

// Wired (W9.4): requests + offers.
export const requestRepository = supabaseGateway
  ? new SupabaseRequestRepository(supabaseGateway)
  : mockRequestRepository;
export const offerRepository = supabaseGateway
  ? new SupabaseOfferRepository(supabaseGateway)
  : mockOfferRepository;

// Wired (W9.5): payments + job progress + ratings + safety.
export const paymentRepository = supabaseGateway
  ? new SupabasePaymentRepository(supabaseGateway)
  : mockPaymentRepository;
export const ratingRepository = supabaseGateway
  ? new SupabaseRatingRepository(supabaseGateway)
  : mockRatingRepository;
export const safetyRepository = supabaseGateway
  ? new SupabaseSafetyRepository(supabaseGateway)
  : mockSafetyRepository;
export const jobProgressRepository = supabaseGateway
  ? new SupabaseJobProgressRepository(supabaseGateway)
  : mockJobProgressRepository;
export const itemFloatRepository = supabaseGateway
  ? new SupabaseItemFloatRepository(supabaseGateway)
  : mockItemFloatRepository;

// Wired (W9.6): wallet + referrals + disputes. Promos stay on the mock
// (CR-20260923-04: no job-independent redemption on the wire).
export const walletRepository = supabaseGateway
  ? new SupabaseWalletRepository(supabaseGateway)
  : mockWalletRepository;
export const referralRepository = supabaseGateway
  ? new SupabaseReferralRepository(supabaseGateway)
  : mockReferralRepository;
export const disputeRepository = supabaseGateway
  ? new SupabaseDisputeRepository(supabaseGateway)
  : mockDisputeRepository;

// Payout accounts (ADR-0034): where earnings and referral money are paid.
export const payoutAccountRepository = supabaseGateway
  ? new SupabasePayoutAccountRepository(supabaseGateway)
  : mockPayoutAccountRepository;

// Wired (W9.7): chat + tracking.
export const chatRepository = supabaseGateway
  ? new SupabaseChatRepository(supabaseGateway)
  : mockChatRepository;
export const trackingRepository = supabaseGateway
  ? new SupabaseTrackingRepository(supabaseGateway)
  : mockTrackingRepository;

// Wired (W9.8): support + settings.
export const supportRepository = supabaseGateway
  ? new SupabaseSupportRepository(supabaseGateway)
  : mockSupportRepository;
export const settingsRepository = supabaseGateway
  ? new SupabaseSettingsRepository(supabaseGateway)
  : mockSettingsRepository;

// Wired (W9.9): customer facial verification.
export const verificationRepository = supabaseGateway
  ? new SupabaseVerificationRepository(supabaseGateway)
  : mockVerificationRepository;

// No backend yet: against a real one they say so instead of serving the mock's invented data.
export const promoRepository = supabaseGateway ? new SupabasePromoRepository() : mockPromoRepository;
export const conciergeRepository = supabaseGateway
  ? new SupabaseConciergeRepository(supabaseGateway)
  : mockConciergeRepository;

// Suskii Meet (2026-10-24).
export const meetupRepository = supabaseGateway
  ? new SupabaseMeetupRepository(supabaseGateway)
  : mockMeetupRepository;

// Suskii Meet v5 account controls (design §7.1). Discovery, chat, statuses
// and games are app-only (OD-39) and have no website repository.
export const meetAccessRepository = supabaseGateway
  ? new SupabaseMeetAccessRepository(supabaseGateway)
  : mockMeetAccessRepository;
export const meetProfileRepository = supabaseGateway
  ? new SupabaseMeetProfileRepository(supabaseGateway)
  : mockMeetProfileRepository;
export const meetSafetyRepository = supabaseGateway
  ? new SupabaseMeetSafetyRepository(supabaseGateway)
  : mockMeetSafetyRepository;
export const meetSubscriptionRepository = supabaseGateway
  ? new SupabaseMeetSubscriptionRepository(supabaseGateway)
  : mockMeetSubscriptionRepository;

// Provider mode (2026-10-24): the website does what the app's provider side does.
export const providerRepository = supabaseGateway
  ? new SupabaseProviderRepository(supabaseGateway)
  : mockProviderRepository;
export const providerJobRepository = supabaseGateway
  ? new SupabaseProviderJobRepository(supabaseGateway)
  : mockProviderJobRepository;
export const mediaUploadRepository = supabaseGateway
  ? new SupabaseMediaUploadRepository(supabaseGateway)
  : mockMediaUploadRepository;
export const providerKycRepository = supabaseGateway
  ? new SupabaseProviderKycRepository(supabaseGateway)
  : mockProviderKycRepository;
export const providerToolsRepository = supabaseGateway
  ? new SupabaseProviderToolsRepository(supabaseGateway)
  : mockProviderToolsRepository;
export const organizationRepository = supabaseGateway
  ? new SupabaseOrganizationRepository(supabaseGateway)
  : mockOrganizationRepository;
