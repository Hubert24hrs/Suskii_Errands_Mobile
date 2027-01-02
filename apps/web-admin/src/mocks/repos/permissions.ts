// The role × action matrix, on its own and import-free at runtime (type imports only), so
// `node --test` can load it alongside the navigation model in src/lib/access.ts.

import type { AdminRole } from '../types';

/**
 * Every permission-checked action in the console. Hidden buttons are not
 * security: each repo method calls requirePermission() on the server side
 * (this mock) before doing anything.
 */
export type AdminAction =
  // Reads
  | 'metrics.read'
  | 'directory.read'
  | 'verification.read'
  | 'jobs.read'
  | 'payments.read'
  | 'referrals.read'
  | 'promos.read'
  | 'disputes.read'
  | 'support.read'
  | 'reports.read'
  | 'sos.read'
  | 'risk.read'
  | 'config.read'
  | 'analytics.read'
  | 'audit.read'
  | 'adminUsers.read'
  | 'aiAdmin.use'
  | 'services.read'
  | 'aiUsage.read'
  | 'aiUsage.people'
  | 'meetVerification.read'
  | 'meetSafety.read'
  | 'onboarding.read'
  // Mutations
  | 'directory.suspend'
  | 'directory.signOut'
  | 'verification.claim'
  | 'verification.review'
  | 'verification.view_document'
  | 'verification.take_back'
  | 'payments.approve'
  | 'jobs.stalled'
  | 'jobs.contact'
  | 'referrals.manage'
  | 'promos.manage'
  | 'disputes.resolve'
  | 'reports.act'
  | 'support.manage'
  | 'support.assign'
  | 'sos.manage'
  | 'sos.contact'
  | 'risk.review'
  | 'config.propose'
  | 'config.approve'
  | 'adminUsers.manage'
  | 'services.manage'
  | 'aiUsage.manage'
  | 'aiUsage.controls'
  | 'meetVerification.view'
  | 'meetVerification.review'
  | 'meetSafety.act'
  | 'meetSafety.approve'
  | 'onboarding.create';

const ALL: AdminRole[] = [
  'super_admin',
  'country_admin',
  'verification_officer',
  'support_agent',
  'finance_officer',
  'dispute_officer',
];

/**
 * A country admin holds verification-officer and support-agent powers inside its countries
 * (private.has_admin_role, 20261210170100), plus onboarding. It is listed explicitly on the
 * operational actions it is meant to use; the platform pages (services, AI usage, Meet
 * selfies) stay with the roles that run them even where the server would also answer.
 */
const COUNTRY_ADMIN: AdminRole = 'country_admin';

const MEET_VERIFIERS: AdminRole[] = ['super_admin', 'verification_officer', 'meet_moderator'];
const MEET_MODERATORS: AdminRole[] = ['super_admin', 'meet_moderator'];

/**
 * The role × action matrix. super_admin is explicitly listed everywhere.
 *
 * It mirrors the role checks in the backend's functions (contracts/v1/rpc-catalog,
 * `requires.admin_roles`), so a button is shown to exactly the people the server will
 * answer. Where the RLS matrix lets a role read rows of a table, the read stays open and
 * the policy decides which rows.
 */
export const PERMISSIONS: Record<AdminAction, AdminRole[]> = {
  'metrics.read': ALL,
  'directory.read': ['super_admin', COUNTRY_ADMIN, 'support_agent', 'verification_officer'],
  'verification.read': ['super_admin', COUNTRY_ADMIN, 'verification_officer'],
  'jobs.read': ALL,
  'payments.read': ['super_admin', 'finance_officer'],
  'referrals.read': ['super_admin', 'finance_officer', 'support_agent', COUNTRY_ADMIN],
  'promos.read': ['super_admin', 'finance_officer', 'support_agent', COUNTRY_ADMIN],
  'disputes.read': ['super_admin', 'dispute_officer'],
  'support.read': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  // user_report_queue, moderation_queue, moderation_case_detail
  'reports.read': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'sos.read': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'risk.read': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'config.read': ['super_admin', 'finance_officer'],
  'analytics.read': ['super_admin', 'finance_officer'],
  'audit.read': ['super_admin'],
  'adminUsers.read': ['super_admin'],
  'aiAdmin.use': ALL,
  // admin_service_catalogue
  'services.read': ['super_admin', 'support_agent', 'verification_officer'],
  // admin_ai_usage_summary: what it costs
  'aiUsage.read': ['super_admin', 'finance_officer'],
  // admin_ai_users: who uses it
  'aiUsage.people': ['super_admin', 'finance_officer', 'support_agent'],

  // suspend_provider / suspend_organization
  'directory.suspend': ['super_admin'],
  // admin_revoke_user_sessions
  'directory.signOut': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'verification.claim': ['super_admin', COUNTRY_ADMIN, 'verification_officer'],
  'verification.review': ['super_admin', COUNTRY_ADMIN, 'verification_officer'],
  'verification.view_document': ['super_admin', COUNTRY_ADMIN, 'verification_officer'],
  // reopen_kyc_step: whoever may decide a step may take the decision back, with a fresh code.
  'verification.take_back': ['super_admin', COUNTRY_ADMIN, 'verification_officer'],
  'payments.approve': ['super_admin', 'finance_officer'],
  // staff_stalled_jobs, staff_check_stalled_job and staff_open_dispute (ADR-0056). A country
  // admin passes as a support agent there (private.has_admin_role), inside its countries.
  'jobs.stalled': ['super_admin', COUNTRY_ADMIN, 'support_agent', 'dispute_officer'],
  // staff_job_contact: the two numbers of a stuck paid job. A dispute officer decides on the
  // case and calls nobody.
  'jobs.contact': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  // A referral campaign is a config change finance may propose.
  'referrals.manage': ['super_admin', 'finance_officer'],
  // A promo is a config change only a super admin proposes (RLS matrix §6, four eyes).
  'promos.manage': ['super_admin'],
  'disputes.resolve': ['super_admin', 'dispute_officer'],
  // resolve_user_report, decide_moderation_case
  'reports.act': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'support.manage': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  // update_ticket takes only these two as the assignee, so a country admin answers but cannot
  // put a ticket in their own name.
  'support.assign': ['super_admin', 'support_agent'],
  'sos.manage': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  // sos_contact_phone: the raiser's number on an open alert in the caller's countries.
  'sos.contact': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'risk.review': ['super_admin', COUNTRY_ADMIN, 'support_agent'],
  'config.propose': ['super_admin'],
  'config.approve': ['super_admin'],
  'adminUsers.manage': ['super_admin'],
  // admin_save_service, admin_set_service_active
  'services.manage': ['super_admin'],
  // admin_set_ai_quota, admin_grant_ai_credits, admin_set_ai_suspension
  'aiUsage.manage': ['super_admin', 'support_agent'],
  // admin_set_ai_budget, admin_set_ai_tier, admin_set_ai_enabled
  'aiUsage.controls': ['super_admin'],

  // Meet photo verification: admin_meet_verification_queue, admin_meet_verification_access
  // (through kyc-document-url) and admin_meet_decide_verification all check exactly these three.
  'meetVerification.read': MEET_VERIFIERS,
  'meetVerification.view': MEET_VERIFIERS,
  'meetVerification.review': MEET_VERIFIERS,

  // Meet reports. Reading them, their pictures and the person, and taking one
  // (admin_meet_report_queue, _report_detail, _user_summary, _take_report).
  'meetSafety.read': MEET_MODERATORS,
  // Deciding one (admin_meet_resolve_report, _decide_case, _suspend, _lift_suspension): needs a
  // fresh code.
  'meetSafety.act': MEET_MODERATORS,
  // What only a super admin does (admin_meet_approve_ban, _correct_birth_date): a fresh code too.
  'meetSafety.approve': ['super_admin'],

  // admin_onboardings_list and the admin-onboard Edge Function (20261210170100).
  'onboarding.read': ['super_admin', COUNTRY_ADMIN],
  'onboarding.create': ['super_admin', COUNTRY_ADMIN],
};
