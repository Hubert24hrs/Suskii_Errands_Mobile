// Repository seam for the admin console. Every screen imports repositories from here,
// never from '@/mocks/repositories' directly — the same rule as apps/web-customer.
//
// The mocks stay the default; every repository switches to its Supabase implementation
// when NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_ANON_KEY are set. Sign-in then
// needs a real staff account and its authenticator app (aal2), because every admin
// function on the backend refuses anything less.

import {
  adminUsersRepository as mockAdminUsersRepository,
  aiAdminRepository as mockAiAdminRepository,
  aiUsageRepository as mockAiUsageRepository,
  analyticsRepository as mockAnalyticsRepository,
  auditRepository as mockAuditRepository,
  configRepository as mockConfigRepository,
  directoryRepository as mockDirectoryRepository,
  disputeRepository as mockDisputeRepository,
  jobsRepository as mockJobsRepository,
  manualPayoutsRepository as mockManualPayoutsRepository,
  meetVerificationRepository as mockMeetVerificationRepository,
  onboardingRepository as mockOnboardingRepository,
  metricsRepository as mockMetricsRepository,
  paymentsRepository as mockPaymentsRepository,
  promoRepository as mockPromoRepository,
  referralRepository as mockReferralRepository,
  riskRepository as mockRiskRepository,
  servicesRepository as mockServicesRepository,
  sessionRepository as mockSessionRepository,
  sosRepository as mockSosRepository,
  supportRepository as mockSupportRepository,
  verificationRepository as mockVerificationRepository,
  db as mockDb,
  mockBehavior,
} from '@/mocks/repositories';
import { MockFinanceRepository } from '@/mocks/repos/finance';
import { MockMeetOpeningRepository } from '@/mocks/repos/meetOpening';
import { MockMeetSafetyRepository } from '@/mocks/repos/meetSafety';
import { MockUserReportsRepository } from '@/mocks/repos/userReports';

import { SupabaseAdminUsersRepository } from './supabase/adminUsersRepository';
import { SupabaseAiUsageRepository, SupabaseServicesRepository } from './supabase/catalogueRepository';
import {
  SupabaseAiAdminRepository,
  SupabaseAnalyticsRepository,
  SupabaseAuditRepository,
  SupabaseConfigRepository,
} from './supabase/configRepository';
import { SupabaseDirectoryRepository } from './supabase/directoryRepository';
import { SupabaseFinanceRepository } from './supabase/financeRepository';
import { SupabaseGateway } from './supabase/gateway';
import { SupabasePromoRepository, SupabaseReferralRepository } from './supabase/growthRepository';
import { SupabaseJobsRepository } from './supabase/jobsRepository';
import { SupabaseManualPayoutsRepository } from './supabase/manualPayoutsRepository';
import { SupabaseMeetOpeningRepository } from './supabase/meetOpeningRepository';
import { SupabaseMeetSafetyRepository } from './supabase/meetSafetyRepository';
import { SupabaseMeetVerificationRepository } from './supabase/meetVerificationRepository';
import { SupabaseOnboardingRepository } from './supabase/onboardingRepository';
import { SupabasePaymentsRepository } from './supabase/paymentsRepository';
import { SupabaseMetricsRepository, SupabaseSessionRepository } from './supabase/sessionRepository';
import {
  SupabaseDisputeRepository,
  SupabaseRiskRepository,
  SupabaseSosRepository,
  SupabaseSupportRepository,
} from './supabase/trustRepository';
import { SupabaseUserReportsRepository } from './supabase/userReportsRepository';
import { SupabaseVerificationRepository } from './supabase/verificationRepository';

export { AppError, ErrorCodes, isAppError, PERMISSIONS } from '@/mocks/repositories';
export type {
  AdminAction,
  AdminConfig,
  AuditFilter,
  CampaignInput,
  ConfigChangeInput,
  DirectoryFilter,
  DirectoryKind,
  ErrorCode,
  JobSearchFilter,
  PaymentFilter,
  PromoInput,
  SignedInAdmin,
  Unsubscribe,
  VerificationFilter,
} from '@/mocks/repositories';
export type { TotpEnrolment } from './supabase/sessionRepository';
export type {
  FinanceFilter,
  FinanceSummaryRow,
  PaymentException,
  PaymentExceptionKind,
} from '@/mocks/repos/finance';

/** Null unless the build has Supabase config. */
export const supabaseGateway = SupabaseGateway.fromEnv();

/** True when the console talks to the real backend rather than the demo mocks. */
export const usingRealBackend = supabaseGateway !== null;

/**
 * Against the real backend, campaigns, promos and staff access change only when a second
 * super admin signs, so the screens say "sent for approval" rather than "done".
 */
export const changesNeedSecondApproval = usingRealBackend;

const gw = supabaseGateway;

export const sessionRepository = gw ? new SupabaseSessionRepository(gw) : mockSessionRepository;
export const metricsRepository = gw ? new SupabaseMetricsRepository(gw) : mockMetricsRepository;
export const directoryRepository = gw
  ? new SupabaseDirectoryRepository(gw)
  : mockDirectoryRepository;
export const verificationRepository = gw
  ? new SupabaseVerificationRepository(gw)
  : mockVerificationRepository;
export const jobsRepository = gw ? new SupabaseJobsRepository(gw) : mockJobsRepository;
export const paymentsRepository = gw ? new SupabasePaymentsRepository(gw) : mockPaymentsRepository;
export const manualPayoutsRepository = gw
  ? new SupabaseManualPayoutsRepository(gw)
  : mockManualPayoutsRepository;
export const referralRepository = gw ? new SupabaseReferralRepository(gw) : mockReferralRepository;
export const promoRepository = gw ? new SupabasePromoRepository(gw) : mockPromoRepository;
export const disputeRepository = gw ? new SupabaseDisputeRepository(gw) : mockDisputeRepository;
export const supportRepository = gw ? new SupabaseSupportRepository(gw) : mockSupportRepository;
export const sosRepository = gw ? new SupabaseSosRepository(gw) : mockSosRepository;
export const riskRepository = gw ? new SupabaseRiskRepository(gw) : mockRiskRepository;
export const configRepository = gw ? new SupabaseConfigRepository(gw) : mockConfigRepository;
export const analyticsRepository = gw
  ? new SupabaseAnalyticsRepository(gw)
  : mockAnalyticsRepository;
export const auditRepository = gw ? new SupabaseAuditRepository(gw) : mockAuditRepository;
export const aiAdminRepository = gw ? new SupabaseAiAdminRepository(gw) : mockAiAdminRepository;
export const adminUsersRepository = gw
  ? new SupabaseAdminUsersRepository(gw)
  : mockAdminUsersRepository;
// The service catalogue and Ask Suskii usage (2026-11-03).
export const servicesRepository = gw ? new SupabaseServicesRepository(gw) : mockServicesRepository;
export const aiUsageRepository = gw ? new SupabaseAiUsageRepository(gw) : mockAiUsageRepository;
// Finance summary and payment exceptions (Flutterwave, 2026-12-05).
export const financeRepository = gw
  ? new SupabaseFinanceRepository(gw)
  : new MockFinanceRepository(mockDb, mockBehavior);
// Meet photo verification: selfies waiting for a person (2026-12-09).
export const meetVerificationRepository = gw
  ? new SupabaseMeetVerificationRepository(gw)
  : mockMeetVerificationRepository;
// Meet reports: what was reported, the person it is about, and what staff decided (2026-12-22).
export const meetSafetyRepository = gw
  ? new SupabaseMeetSafetyRepository(gw)
  : new MockMeetSafetyRepository(mockDb, mockBehavior);
// What has to be true before Meet opens, and who may use it before that (2026-12-22).
export const meetOpeningRepository = gw
  ? new SupabaseMeetOpeningRepository(gw)
  : new MockMeetOpeningRepository(mockDb, mockBehavior);
// Reports about errands, people and meet-ups, and what the filter found (2026-12-22).
export const userReportsRepository = gw
  ? new SupabaseUserReportsRepository(gw)
  : new MockUserReportsRepository(mockDb, mockBehavior);
// Onboarding people and businesses: super admins anywhere, country admins in their countries
// (2026-12-10).
export const onboardingRepository = gw
  ? new SupabaseOnboardingRepository(gw)
  : mockOnboardingRepository;
