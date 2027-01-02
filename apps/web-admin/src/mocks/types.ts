// Admin-scope types for the M8 internal console mock layer. Shapes mirror the
// official contracts style from packages/suskii_domain / apps/web-customer:
// Money is always integer minor units + ISO 4217, derived amounts arrive as
// server-style quote objects, and the client never computes them.

import type { MoneyLike } from '../lib/money';

export type Money = MoneyLike;

export interface GeoPoint {
  latitude: number;
  longitude: number;
}

// ---------------------------------------------------------------------------
// Session & staff
// ---------------------------------------------------------------------------

export type AdminRole =
  | 'super_admin'
  | 'verification_officer'
  | 'support_agent'
  | 'finance_officer'
  | 'dispute_officer'
  // Suskii Meet's moderators (20261126120000); the console shows them the Meet selfie queue.
  | 'meet_moderator'
  // One country's (or a few countries') administrator (20261210170000): verification and
  // support inside its country_scope, plus onboarding people and businesses.
  | 'country_admin';

export interface AdminUser {
  id: string;
  name: string;
  email: string;
  /** The role the console shows; with several, super_admin wins, else the first. */
  role: AdminRole;
  /** Every role the staff member holds (the backend allows several). */
  roles?: AdminRole[];
  /** ISO country codes the staff member is confined to; null or absent means every country. */
  countryScope?: string[] | null;
  mfaEnrolled: boolean;
  active: boolean;
  createdAt: Date;
  lastSignInAt?: Date;
}

/**
 * A payout the gateway has not answered for a day (`staff_stuck_payouts`, ADR-0057). Finance looks
 * the transfer up in the gateway's dashboard and records what it showed; nobody marks it paid or
 * failed by hand, because only the gateway decides that.
 */
export interface StuckPayout {
  payoutId: string;
  /** `requested`, `submitted` or `pending`: the gateway has not given a final answer. */
  status: string;
  amount: Money;
  country: string;
  gateway: string;
  /** What finance searches the gateway's dashboard by. */
  transferId?: string;
  reference?: string;
  stuckSince: Date;
  hoursStuck: number;
  lastCheckedAt?: Date;
}

/**
 * A payout sent by a person from the company's own bank account or mobile money, because the
 * gateway may not send it (`staff_manual_payouts`, ADR-0066).
 */
export interface ManualPayout {
  payoutId: string;
  createdAt: Date;
  kind: 'job' | 'withdrawal';
  requestId?: string;
  amount: Money;
  country: string;
  providerName: string;
  holderName: string;
  rail: PayoutRail;
  institutionName: string;
  accountMasked: string;
  nameCheck: PayoutNameCheck;
  /** `requested`: to pay. `submitted`: somebody is paying it. The rest are finished. */
  status: 'requested' | 'submitted' | 'succeeded' | 'failed' | 'reversed';
  takenById?: string;
  takenByName?: string;
  takenAt?: Date;
  /** Why the server will not hand it out now. */
  blockedReason?: 'chargeback_review' | 'balance_short' | 'own_payout';
  /** What to write as the transfer's description, so the two sides can be matched later. */
  narration: string;
  bankReference?: string;
  fee?: Money;
  finishedAt?: Date;
  finishedByName?: string;
  note?: string;
}

export type PayoutRail = 'bank' | 'mobile_money';

/** Who compared the account's name with its holder: the gateway, our staff, or nobody. */
export type PayoutNameCheck = 'matched' | 'staff' | 'failed' | 'not_available';

export type ManualPayoutOutcome = 'paid' | 'not_sent' | 'refused' | 'returned';

/** An account number, sent only to the person who asked for it, each time on the audit log. */
export interface PayoutAccountNumber {
  accountNumber: string;
  holderName: string;
  institutionName: string;
  rail: PayoutRail;
  /** When this person took the payout. Not sent for an account that is only looked at. */
  takenAt?: Date;
}

/** One currency's by-hand payouts. `advanced`: sent by the company and not taken back yet. */
export interface ManualPayoutTotals {
  currency: string;
  byHandOn: boolean;
  waitingCount: number;
  waiting: Money;
  paidCount: number;
  paid: Money;
  fees: Money;
  advanced: Money;
}

/** A payout account whose name nobody has checked, so nothing can be paid into it yet. */
export interface UncheckedPayoutAccount {
  accountId: string;
  createdAt: Date;
  country: string;
  personId?: string;
  personName: string;
  holderName: string;
  rail: PayoutRail;
  institutionName: string;
  accountMasked: string;
  nameCheck: PayoutNameCheck;
  /** The person's finished jobs that are paid once one of their accounts is checked. */
  waiting: Money;
}

/**
 * A paid job with no progress for two days (`staff_stalled_jobs`, ADR-0056). Support asks both
 * sides, then either records that it is moving or puts it under review.
 */
/** The two people of a job, as `staff_job_contact` names them. */
export type JobParty = 'customer' | 'provider';

export interface StalledJob {
  requestId: string;
  /** One of `paid_held`, `assigned`, `en_route`, `arrived`, `in_progress`. */
  status: JobStatus;
  country: string;
  stalledSince: Date;
  hoursStalled: number;
  lastCheckedAt?: Date;
}

export interface AdminSession {
  adminId: string;
  /** 30-minute sliding expiry, checked on every call (ERR_SESSION_EXPIRED). */
  expiresAt: Date;
  /** Set by reauth(); sensitive mutations require this to be < 5 min old. */
  reauthenticatedAt?: Date;
}

// ---------------------------------------------------------------------------
// Overview metrics
// ---------------------------------------------------------------------------

/**
 * What is waiting for staff. A count is missing when the server does not show it to this role, and
 * NaN when the server did not send it to anybody.
 */
export interface WaitingCounts {
  ticketsWaiting?: number;
  kycWaiting?: number;
  withdrawalsWaiting?: number;
  payoutsByHandWaiting?: number;
  exportsWaiting?: number;
  reportsWaiting?: number;
  meetReportsWaiting?: number;
  meetSelfiesWaiting?: number;
}

export interface CountryMetrics extends WaitingCounts {
  country: string;
  currency: string;
  dau: number;
  activeJobs: number;
  offersPerRequest: number;
  /** Absent for a role that may not read money (the KPIs draw the same line). */
  gmv?: Money;
  holdBalance?: Money;
  openDisputes: number;
  openSos: number;
  /** For how many whole hours the oldest Meet selfie has waited. Absent when none does. */
  meetSelfiesOldestHours?: number;
}

// ---------------------------------------------------------------------------
// Directory (users / providers / businesses / workers / vehicles)
// ---------------------------------------------------------------------------

/** `invited` and `removed` are a member of a business; nothing else can be either. */
export type ManagedStatus = 'active' | 'suspended' | 'invited' | 'removed';
export type TrustLevel =
  | 'new'
  | 'established'
  | 'trusted'
  | 'flagged'
  | 'verified'
  | 'elite';
export type VerificationStatus =
  | 'unverified'
  | 'pending'
  | 'in_review'
  | 'verified'
  | 'rejected'
  | 'suspended'
  | 'expired';

export interface SuspensionRecord {
  reason: string;
  byAdminId?: string;
  at: Date;
  /** Suspensions end; the backend refuses one without an end date. */
  until?: Date;
}

export interface ManagedUser {
  id: string;
  name: string;
  /** Absent on the real backend: staff confirm a number they have, they do not read one. */
  phone?: string;
  country: string;
  status: ManagedStatus;
  trustLevel?: TrustLevel;
  verificationStatus: VerificationStatus;
  jobsCount?: number;
  totalSpend?: Money;
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedProvider {
  id: string;
  name: string;
  phone?: string;
  country: string;
  status: ManagedStatus;
  trustLevel?: TrustLevel;
  verificationStatus: VerificationStatus;
  rating?: number;
  completedJobs?: number;
  businessId?: string;
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedBusiness {
  id: string;
  name: string;
  registrationNumber: string;
  country: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  providerIds: string[];
  joinedAt: Date;
  suspension?: SuspensionRecord;
}

export interface ManagedWorker {
  id: string;
  name: string;
  businessId: string;
  role: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  /** They have a provider account of their own, which is what a suspension is kept on. */
  isProvider: boolean;
  suspension?: SuspensionRecord;
}

export interface ManagedVehicle {
  id: string;
  plate: string;
  make?: string;
  model?: string;
  /** Vehicle type key (motorcycle, car, van, …) where make and model are not recorded. */
  type?: string;
  ownerProviderId: string;
  status: ManagedStatus;
  verificationStatus: VerificationStatus;
  suspension?: SuspensionRecord;
}

// ---------------------------------------------------------------------------
// Verification queues
// ---------------------------------------------------------------------------

export type VerificationKind =
  | 'id_document'
  | 'facial'
  | 'police_clearance'
  | 'vehicle_document'
  | 'provider_details'
  | 'business_document';

export type VerificationQueueStatus = 'queued' | 'in_review' | 'approved' | 'rejected';

export interface VerificationQueueItem {
  id: string;
  kind: VerificationKind;
  /** Who/what is being verified. */
  subjectType: 'user' | 'provider' | 'business' | 'worker' | 'vehicle';
  subjectId: string;
  subjectName: string;
  country: string;
  submittedAt: Date;
  status: VerificationQueueStatus;
  priority: 'normal' | 'high';
  claimedByAdminId?: string;
  reviewedAt?: Date;
  /** Rejection reason key (localization key, never raw text). */
  decisionReasonKey?: string;
  /** The backend's own step kind (government_id, address, …) when it is finer than `kind`. */
  stepKind?: string;
  /** Documents in `kyc-docs`, each viewable through a 60-second grant. */
  uploadRefs?: string[];
}

/** One thing a person typed for a step (`id_number`, `line1`, …), as an officer reads it. */
export interface StepDetailField {
  /** The server's key; the console labels the ones it knows. */
  key: string;
  value: string;
}

/** Somebody's document, opened to be looked at once. Every opening is audit-logged. */
export interface OpenedDocument {
  itemId: string;
  /** The document itself and never its link, so the browser keeps no copy of it. */
  file: Blob;
  /** Which of the item's documents it is, when the item names them. */
  uploadRef?: string;
}

// ---------------------------------------------------------------------------
// One person's ID (20261230210400_officer_sees_the_whole_id.sql)
// ---------------------------------------------------------------------------

/** An ID is two steps on the server: the number somebody typed (`government_id`) and the photo they
 * took of it (`id_document_capture`). Each is decided by itself. */
export type IdHalfName = 'number' | 'photo';

/** `public.kyc_step_status`. */
export type KycStepStatus =
  | 'not_started'
  | 'consent_pending'
  | 'in_progress'
  | 'in_review'
  | 'verified'
  | 'rejected'
  | 'expired';

export interface IdHalf {
  stepId: string;
  status: KycStepStatus;
  /** Why it was refused, as the server's key (`kycRejectMismatch`). */
  reasonKey?: string;
  submittedAt?: Date;
  /**
   * When it was decided, as the text the server wrote and never as a Date: it has microseconds,
   * which a Date cuts, and it names the approval that is taken back (`reopen_kyc_step`). Missing for
   * an approval given a moment ago, until it has been read.
   */
  reviewedAt?: string;
}

export interface IdPhoto extends IdHalf {
  /** The files behind it in `kyc-docs`, each once. */
  uploadRefs: string[];
}

/** What is on file about somebody's ID. The server writes down that it was opened before it answers,
 * so it is read once for each opening. It lives in the page and nowhere else. */
export interface IdDetails {
  idType: string;
  idNumber: string;
  /** Two letters. */
  issuingCountry: string;
  /** False where nobody named a country, and it is then only the one of the account. */
  issuingCountryGiven: boolean;
  /** As printed on the ID. Missing where the person was not asked. */
  firstName?: string;
  lastName?: string;
  /** `YYYY-MM-DD`. */
  dateOfBirth?: string;
}

/** How one person's ID stands, without what is on it. */
export interface IdCase {
  personId: string;
  /** Null for a half that was never sent. */
  number: IdHalf | null;
  photo: IdPhoto | null;
  /** Whether the number itself is there. A refused one is not kept. */
  numberOnFile: boolean;
  /** The same number is on file for another account, under another country. */
  numberOnAnotherAccount: boolean;
  /** Until when they are suspended as a provider, as it was when this was read. */
  suspendedUntil?: Date;
}

/** The two steps of one ID, as far as a list knows them. */
export interface IdStepIds {
  number?: string;
  photo?: string;
}

/** One opening of an ID. */
export interface OpenedId {
  idCase: IdCase;
  details: IdDetails | null;
  /** The first of the photo's files. */
  file: OpenedFile | null;
  /** Why that file did not come, when there is one. What the person typed is there all the same. */
  fileError?: unknown;
}

export interface OpenedFile {
  uploadRef: string;
  /** The file itself and never its link, so the browser keeps no copy of it. */
  blob: Blob;
}

/** The last decision on one step (`kyc_decided_steps`): out of the last 90 days, and older approvals of
 * a provider who is suspended or was until lately. */
export interface DecidedStep {
  stepId: string;
  personId: string;
  personName?: string;
  country: string;
  /** The server's step kind (`government_id`, `address`, …). */
  stepKind: string;
  decision: 'approved' | 'rejected';
  /** The server's key for the reason of a refusal. */
  reasonKey?: string;
  /** Who decided. Missing where no member of staff did. */
  reviewerName?: string;
  /** As the server wrote it, see `IdHalf.reviewedAt`. It also says where the next page begins. */
  reviewedAt: string;
  /** Of an approved ID number: until when its provider is suspended. */
  suspendedUntil?: Date;
}

// ---------------------------------------------------------------------------
// Meet photo verification (20261126120800_meet_v5_verification.sql)
// ---------------------------------------------------------------------------

/** The poses `meet_verification_pose` hands out (the CHECK on meet_verifications.pose_key). */
export type MeetPoseKey =
  | 'two_fingers_left'
  | 'thumb_up'
  | 'hand_on_chin'
  | 'touch_ear'
  | 'wave_right'
  | 'point_up';

/** The reasons `admin_meet_decide_verification` accepts for a rejection, and no others. */
export const MEET_VERIFICATION_REJECT_REASONS = [
  'pose_mismatch',
  'not_same_person',
  'not_clear',
  'no_face',
  'underage_appearance',
  'other',
] as const;

export type MeetVerificationRejectReason = (typeof MEET_VERIFICATION_REJECT_REASONS)[number];

/** One of the profile's photos, as the queue names it: a path in `meet-media`, never a URL. */
export interface MeetVerificationPhoto {
  photoId: string;
  position: number;
  status: 'pending_review' | 'approved';
  mediaPath: string;
  thumbPath?: string;
}

/** A selfie waiting for a person (`admin_meet_verification_queue`). */
export interface MeetVerificationItem {
  id: string;
  profileId: string;
  firstName: string;
  country: string;
  poseKey: MeetPoseKey | string;
  submittedAt: Date;
  /** The profile already carries the tick from an earlier attempt. */
  alreadyVerified: boolean;
  /** Attempts submitted or decided in the last 30 days, this one included. */
  attempts30d: number;
  photos: MeetVerificationPhoto[];
}

/** What the reviewer looks at until `expiresAt`: the selfie and the profile photos. Held in screen state only. */
export interface MeetVerificationImages {
  verificationId: string;
  selfie: Blob;
  /** null where a photo could not be read. */
  photos: Array<MeetVerificationPhoto & { image: Blob | null }>;
  expiresAt: Date;
}

export interface MeetVerificationDecision {
  verificationId: string;
  status: 'approved' | 'rejected';
}

// ---------------------------------------------------------------------------
// Meet reports (20261126120300_meet_v5_safety.sql)
// ---------------------------------------------------------------------------

/** The reasons `meet_report` takes. A code this console does not know yet arrives as it is. */
export type MeetReportReason =
  | 'underage'
  | 'child_safety'
  | 'fake_or_impersonation'
  | 'scam_or_money_request'
  | 'asking_for_gifts'
  | 'sexual_content'
  | 'harassment'
  | 'hate'
  | 'threat_or_violence'
  | 'contact_sharing'
  | 'spam'
  | 'offline_safety'
  | 'other';

/** `reviewing` is a report somebody took; `actioned` and `dismissed` are closed. */
export type MeetReportStatus = 'open' | 'reviewing' | 'escalated' | 'actioned' | 'dismissed';

/** What `admin_meet_resolve_report` accepts. */
export type MeetReportOutcome =
  | 'dismissed'
  | 'content_removed'
  | 'warned'
  | 'restricted'
  | 'suspended'
  | 'escalated';

/** `none`: a child safety report that names nobody. */
export type MeetReportSubjectKind =
  | 'meet_profile'
  | 'meet_photo'
  | 'meet_prompt'
  | 'meet_message'
  | 'meet_status'
  | 'meet_game_answer'
  | 'meet_reach'
  | 'meetup'
  | 'none';

/** Who on the staff said "I have this one", and when. */
export interface TakenBy {
  accountId: string;
  /** Missing when their account has no name. */
  name?: string;
  at: Date;
}

/** The reasons `admin_meet_suspend` accepts, and no others. */
export const MEET_SUSPENSION_REASONS = [
  'harassment',
  'scam',
  'solicitation',
  'sexual_content',
  'underage',
  'child_safety',
  'fake_profile',
  'ban_evasion',
  'other',
] as const;

export type MeetSuspensionReason = (typeof MEET_SUSPENSION_REASONS)[number];

/** A row of `admin_meet_report_queue`. */
export interface MeetReportItem {
  id: string;
  /**
   * `system`: raised by our own check (a photo or selfie refused as under 18), or handed over from
   * the Reports page (a `meetup` reported for child safety).
   */
  origin: 'member' | 'system';
  reason: MeetReportReason | (string & {});
  subjectKind: MeetReportSubjectKind | (string & {});
  status: MeetReportStatus;
  outcome?: MeetReportOutcome | (string & {});
  dueAt: Date;
  createdAt: Date;
  resolvedAt?: Date;
  /** The moderation case behind reported content. A profile has none. */
  caseId?: string;
  /** This report hides the profile from other people while it is open. */
  held: boolean;
  /** Missing while nobody has it. */
  taken?: TakenBy;
}

export interface MeetEvidenceMessage {
  /** `other`: the person they were talking to. `suskii`: a line the app wrote itself. */
  from: 'subject' | 'other' | 'suskii';
  kind: string;
  body?: string;
  at?: Date;
}

/** What was saved when the report was made, by kind. */
export type MeetEvidence =
  | {
      kind: 'profile';
      firstName?: string;
      bio?: string;
      intent?: string;
      prompts: Array<{ key: string; answer: string }>;
      /** Missing when only the words were read. */
      photoCount?: number;
    }
  | { kind: 'photo'; position?: number; refusedAsUnder18: boolean }
  | { kind: 'prompt'; key: string; answer?: string }
  | { kind: 'message'; message: MeetEvidenceMessage; before: MeetEvidenceMessage[] }
  | {
      kind: 'status';
      photo: boolean;
      body?: string;
      audience?: string;
      postedAt?: Date;
      refusedAsUnder18: boolean;
    }
  | { kind: 'game_answer'; gameKey: string; question?: string; answer?: string; answeredAt?: Date }
  /** A selfie refused as under 18. The selfie itself is not part of the report. */
  | { kind: 'verification'; firstName?: string }
  /** A meet-up somebody reported, which staff took down on the Reports page. */
  | {
      kind: 'meetup';
      title?: string;
      text?: string;
      venue?: string;
      startsAt?: Date;
      endsAt?: Date;
      going: number;
      firstName?: string;
    }
  /** Nobody was named, so there was nothing to save. */
  | { kind: 'none' }
  /** Deleted: the time it is kept after closing has passed. */
  | { kind: 'erased' }
  /** A kind this console does not know yet. */
  | { kind: 'unknown' };

/** `admin_meet_report_detail`. */
export interface MeetReportDetail extends MeetReportItem {
  /** Account ids. Missing when that account was deleted, or when nobody was named. */
  reporterId?: string;
  subjectId?: string;
  /** Where each of the two has their account. */
  reporterCountry?: string;
  subjectCountry?: string;
  /** The reporter's own words. */
  details?: string;
  /** The staff note written when it was last decided. */
  note?: string;
  /** The staff account that closed it. */
  resolvedBy?: string;
  evidence: MeetEvidence;
  /** Paths in `meet-media`, never URLs. */
  picturePaths: string[];
  capturedAt?: Date;
  /** Set once the report is closed: when the evidence is deleted. */
  keptUntil?: Date;
  /** `permanent` is a confirmed ban. */
  suspendedUntil?: Date | 'permanent';
  /**
   * Child safety and under 18 only: the whole profile as it is now, because one message or one
   * photo does not show how old somebody is.
   */
  profileNow?: { profile: MeetEvidence; picturePaths: string[] };
}

/** A report about the person, and what became of it. */
export interface MeetPersonReport {
  id: string;
  reason: string;
  status: MeetReportStatus;
  outcome?: string;
  createdAt: Date;
}

export interface MeetPersonRestriction {
  scope: string;
  source: string;
  reason?: string;
  startsAt: Date;
  endsAt: Date;
  liftedAt?: Date;
}

export interface MeetPersonSuspension {
  id: string;
  reason: string;
  startsAt: Date;
  /** Missing on a permanent ban. */
  endsAt?: Date;
  /** A permanent ban was asked for, and no super admin has signed it yet. */
  banRequested: boolean;
  /** The request for a permanent ban, signed or not. Only a super admin lifts such a one. */
  approvalId?: string;
  liftedAt?: Date;
  decidedBy?: string;
  /** Why, in the words of the staff member who decided it. */
  note?: string;
}

/** A photo that was refused, or taken down later. What an appeal is about. */
export interface MeetRefusedPhoto {
  id: string;
  status: string;
  reason: string;
  decidedBy?: string;
  decidedAt?: Date;
  /** Empty for one that was taken down: its files are erased. */
  picturePaths: string[];
}

/** `admin_meet_user_summary`: the person as they are now, not when they were reported. */
export interface MeetPerson {
  accountId: string;
  country?: string;
  eligibility?: { status: string; method?: string; age?: number };
  profile?: {
    status: string;
    discoverable: boolean;
    paused: boolean;
    holdReason?: string;
    verified: boolean;
    createdAt: Date;
  };
  photos: Array<{ status: string; count: number }>;
  /** Every report about them by reason, the one being read included. */
  reports: Array<{ reason: string; count: number }>;
  /** The latest of them, the newest first. */
  recentReports: MeetPersonReport[];
  /** What the app blocked in the last 30 days. */
  events: Array<{ kind: string; count: number }>;
  restrictions: MeetPersonRestriction[];
  suspensions: MeetPersonSuspension[];
  /** The latest 20, newest first. */
  refusedPhotos: MeetRefusedPhoto[];
  /** Names of the staff who decided any of it, by account, as far as the reader may know them. */
  staff: Record<string, string | undefined>;
}

/** A row of `approvals`: somebody suspended whom a super admin who did not ask for it may ban for good. */
export interface MeetBanRequest {
  approvalId: string;
  accountId: string;
  reason: string;
  requestedBy: string;
  requestedByName?: string;
  requestedAt: Date;
}

/** What `admin_meet_correct_birth_date` made of it: the server's own count of their age. */
export interface MeetAgeDecision {
  adult: boolean;
  age?: number;
}

/** A line of the opening checklist (`admin_meet_readiness`). */
export interface MeetChecklistItem {
  id: string;
  /** What cannot open without it: `m1` Meet for everybody, `vip_testers` and `vip` paid plans. */
  gates: string[];
  done: boolean;
  /** Worked out by the server, so nobody ticks it. */
  auto: boolean;
  /** Who ticked it or took the tick away last, and what they wrote. Empty when nobody has yet. */
  changedBy?: string;
  changedByName?: string;
  changedAt?: Date;
  note?: string;
}

/** Somebody who may use Meet while it is closed to everybody else (`admin_meet_testers`). */
export interface MeetTester {
  accountId: string;
  name?: string;
  country?: string;
  note?: string;
  addedBy?: string;
  addedByName?: string;
  addedAt: Date;
}

/** RB-17 section 2: what a photo may be refused for, in the order it is checked, and no others. */
export const MEET_PHOTO_REASONS = [
  'underage_appearance',
  'explicit',
  'contact_details',
  'violence',
  'not_a_person',
  'not_you',
  'reused',
  'low_quality',
  'other',
] as const;

export type MeetPhotoReason = (typeof MEET_PHOTO_REASONS)[number];

/** A row of `admin_meet_moderation_queue`: something on Meet that waits for a person. */
export interface MeetWaitingItem {
  caseId: string;
  /** What it is, or the person themselves when a count of strikes brought them here. */
  kind: Exclude<MeetReportSubjectKind, 'meet_reach' | 'none'> | (string & {});
  /** 1 is somebody who may be under 18. The server sorts by it. */
  priority: number;
  dueAt: Date;
  /** What the checks wrote about it, as codes, each once. */
  labels: string[];
  /** What Google's check of the picture said, unless it found nothing. */
  photoCheck?: { result: 'flagged' | 'unavailable'; found: string[]; smallCopyOnly: boolean };
  /** Nobody can see a new member before one photo of theirs is allowed. */
  firstPhoto: boolean;
  /** Reports about it that are still open. They decide it, not this list. */
  openReports: number;
  /** Other accounts with the very same picture file. */
  sameFileAccounts: number;
  /** Missing when the account was deleted. */
  accountId?: string;
  country?: string;
  /** `gone`: deleted or taken down since, so nobody can see it whatever is decided. */
  visibility: 'shown' | 'hidden' | 'gone';
  /** Missing when nothing of it is left. */
  content?: MeetEvidence;
  /** Paths in `meet-media`: the picture, then its small copy. */
  picturePaths: string[];
  /** Their profile is hidden now, by a report or by words of theirs about a child. */
  held: boolean;
  /** Priority 1 only: the whole profile, because one line does not show how old somebody is. */
  profileNow?: { profile: MeetEvidence; picturePaths: string[] };
}

// ---------------------------------------------------------------------------
// Reports about errands, people and meet-ups, and what the filter found in what people wrote
// ---------------------------------------------------------------------------

/** One report that waits (`user_report_queue`). */
export interface UserReport {
  id: string;
  kind: 'errand' | 'meetup';
  /** `reviewing` is a report somebody on the staff has taken. */
  status: 'open' | 'reviewing';
  reason: string;
  /** What the person who reported it wrote. */
  details?: string;
  createdAt: Date;
  /** Child safety, in this report or in another one about the same thing. */
  urgent: boolean;
  dueAt: Date;
  /** Missing while nobody has it. */
  taken?: TakenBy;
  /** When it was sent to a super admin, who is the only one to close it after that. */
  escalatedAt?: Date;
  /** Shared by every report about the same meet-up: staff close them together. */
  caseId?: string;
  reporterId?: string;
  reporterName?: string;
  reporterCountry?: string;
  /** Who it is about. Empty when nobody was named, or their account is deleted. */
  subjectId?: string;
  subjectName?: string;
  subjectCountry?: string;
  /** They are hidden on Meet for as long as this report is open. */
  hidesSubject: boolean;
  errand?: { id: string; text?: string; status: string };
  meetup?: { title: string };
}

/** What a case is about, as it is now. `gone` was deleted while it waited. */
export type CaseContent =
  | { kind: 'request'; id: string; label?: string; text?: string; status: string }
  | { kind: 'message'; errandId?: string; text?: string }
  | { kind: 'rating'; errandId?: string; stars: number; tags: string[]; text?: string }
  | {
      kind: 'meetup';
      title: string;
      text?: string;
      venue: string;
      startsAt: Date;
      endsAt: Date;
      status: string;
      going: number;
      hostName?: string;
      /** It went with its host's account. This is the copy its first report kept. */
      erased: boolean;
    }
  | { kind: 'profile'; name?: string }
  | { kind: 'gone' }
  | { kind: 'unknown' };

/** Why a case was opened: a rule that matched, or a reason somebody gave. */
export interface CaseFinding {
  rule?: string;
  category?: string;
  reason?: string;
  /** It is in the note about finding the place, which staff are not shown. */
  inPlaceNote: boolean;
}

/** A case nobody has decided and no open report shows (`moderation_queue`). */
export interface FoundItem {
  caseId: string;
  kind: string;
  /** Who wrote it. Empty when their account is deleted. */
  authorId?: string;
  createdAt: Date;
  /** `report` when somebody reported it: then nobody is told that it may stay. */
  source: string;
  findings: CaseFinding[];
}

/** One case with what it is about (`moderation_case_detail`). */
export interface CaseDetail extends FoundItem {
  /** Where whoever wrote it has their account. */
  authorCountry?: string;
  /** Staff took it down before. Somebody who had been going may still report it. */
  takenDown: boolean;
  content: CaseContent;
}

// ---------------------------------------------------------------------------
// Jobs (requests / offers / timeline / map)
// ---------------------------------------------------------------------------

export type JobStatus =
  | 'draft'
  | 'published'
  | 'offers_received'
  | 'negotiating'
  | 'agreed'
  | 'payment_pending'
  | 'paid_held'
  | 'assigned'
  | 'en_route'
  | 'arrived'
  | 'in_progress'
  | 'completed_by_provider'
  | 'confirmed'
  | 'settlement_pending'
  | 'settled'
  | 'closed'
  | 'expired'
  | 'disputed'
  | 'refunded'
  | 'cancelled';

export interface JobTimelineEvent {
  status: JobStatus | 'created';
  at: Date;
  actor: 'customer' | 'provider' | 'system' | 'admin';
  note?: string;
}

export interface JobAdminView {
  id: string;
  title: string;
  categoryId: string;
  country: string;
  customerId: string;
  customerName: string;
  providerId?: string;
  providerName?: string;
  status: JobStatus;
  agreedPrice?: Money;
  offersCount: number;
  createdAt: Date;
  timeline: JobTimelineEvent[];
  /** Approximate route polyline for the live map (origin → destination). */
  routePoints: GeoPoint[];
  /** Latest known courier position while in_progress. */
  livePosition?: GeoPoint;
}

export type JobChatKind = 'text' | 'image' | 'voice_note' | 'location' | 'offer_card' | 'system';

/** One line of an errand's chat, as staff read it. */
export interface JobChatMessage {
  id: string;
  from: 'customer' | 'provider' | 'system';
  /** Undefined when the sender's profile is gone or out of the reader's reach. */
  name?: string;
  kind: JobChatKind;
  text?: string;
  /** A picture or a voice note, signed for a short while. */
  url?: string;
  /** Kept from the other person by the rules or by staff. */
  withheld: boolean;
  at: Date;
}

// ---------------------------------------------------------------------------
// Payments (holds / payouts / withdrawals)
// ---------------------------------------------------------------------------

export type PaymentAdminKind = 'hold' | 'payout' | 'withdrawal';

export type PaymentAdminStatus =
  | 'held'
  | 'pending'
  | 'processing'
  | 'completed'
  | 'failed'
  | 'refunded';

export type ApprovalState =
  | 'none'
  | 'single_pending'
  | 'awaiting_second'
  | 'approved'
  | 'rejected';

export interface ApprovalRecord {
  state: ApprovalState;
  /** Admins who have approved so far, in order. */
  approverIds: string[];
  rejectedByAdminId?: string;
  requestedAt?: Date;
  decidedAt?: Date;
}

/** What a customer payment was for (`payments.kind`). */
export type CustomerPaymentPurpose = 'job' | 'tip' | 'float_top_up';

/**
 * The amounts the server recorded for one money movement, displayed as they are and never
 * derived from one another. Which lines exist depends on the kind.
 *
 * The platform bears every gateway and transfer fee (ADR-0034), so no line is an amount "less
 * the fee": a payout reaches the provider whole, and the fee on a customer payment is the
 * platform's cost. The customer's service charge and the provider's commission are the
 * platform's two halves of its revenue (ADR-0040); each side only ever sees its own.
 */
export interface PaymentAmounts {
  /**
   * What moved. A hold: everything the customer paid. A payout: what was sent to the
   * provider. A withdrawal: what was asked for.
   */
  total: Money;
  /** Holds: what the customer paid for. A kind this console does not know arrives as-is. */
  purpose?: CustomerPaymentPurpose | (string & {});
  /** Holds: the job's part of the payment, the agreed price less any promo. */
  job?: Money;
  /** Holds: the promo taken off the price, which the platform funds. */
  promoDiscount?: Money;
  /** Holds: charged to the customer on top of the price. The provider never sees it. */
  serviceCharge?: Money;
  /** The service charge's rate as charged, in basis points (500 = 5%). Absent before ADR-0040. */
  serviceChargeBps?: number;
  /** Holds: money for goods bought on the customer's behalf. */
  goodsMoney?: Money;
  /** Holds: the customer's share of the gateway fee on the goods money, where one applies. */
  goodsMoneyFee?: Money;
  /** Holds and payouts: what the gateway charged to collect or send it. The platform's cost. */
  processingFee?: Money;
}

export interface PaymentAdminView {
  id: string;
  kind: PaymentAdminKind;
  country: string;
  /** Counterparty: job id for holds, provider id for payouts,
   *  provider/business id for withdrawals. */
  referenceId: string;
  counterpartyName: string;
  /** Server-recorded amounts: the admin console displays them, never derives them. */
  amounts: PaymentAmounts;
  status: PaymentAdminStatus;
  approval: ApprovalRecord;
  /** Signatures this withdrawal needs (the country pack's threshold decides one or two). */
  approvalsRequired?: number;
  createdAt: Date;
}

// ---------------------------------------------------------------------------
// Referrals
// ---------------------------------------------------------------------------

export interface ReferralAttribution {
  id: string;
  referrerId: string;
  referrerName: string;
  refereeId: string;
  refereeName: string;
  country: string;
  attributedAt: Date;
  qualifyingJobs: number;
  /** Total commission earned by the referrer from this referee (server-set). */
  commissionEarned: Money;
}

export type ReferralFlagReason =
  | 'self_referral_suspected'
  | 'device_cluster'
  | 'velocity_abuse'
  | 'payment_reuse';

export interface ReferralFlaggedCase {
  id: string;
  attributionId: string;
  reason: ReferralFlagReason;
  signals: string[];
  flaggedAt: Date;
  status: 'open' | 'dismissed' | 'confirmed_abuse';
  reviewedByAdminId?: string;
}

export interface ReferralCampaign {
  id: string;
  name: string;
  country: string;
  /**
   * The referrer's share of the platform's commission, in basis points (OD-01: a referral
   * is a commission rate, not a fixed reward).
   */
  rateBps: number;
  /** What the campaign may pay out in total; absent means no cap. */
  budget?: Money;
  /** `pending_approval`: proposed, waiting for a second signature (four eyes). */
  status: 'active' | 'paused' | 'ended' | 'pending_approval';
  startsAt: Date;
  endsAt?: Date;
}

// ---------------------------------------------------------------------------
// Promos
// ---------------------------------------------------------------------------

export interface PromoCampaign {
  id: string;
  code: string;
  country: string;
  /** Percentage off (0–100); caps and budgets are server-set Money. */
  discountPercent: number;
  /** A fixed amount off instead of a percentage. */
  discountFixed?: Money;
  maxDiscount?: Money;
  /** Absent means no cap. */
  budget?: Money;
  spent: Money;
  /** Absent means unlimited. */
  maxRedemptions?: number;
  redemptions: number;
  /** `pending_approval`: proposed, waiting for a second signature (four eyes). */
  status: 'draft' | 'active' | 'paused' | 'expired' | 'pending_approval';
  startsAt: Date;
  endsAt?: Date;
}

// ---------------------------------------------------------------------------
// Disputes
// ---------------------------------------------------------------------------

export interface DisputeEvidenceRef {
  id: string;
  kind: 'photo' | 'chat_excerpt' | 'location_log' | 'payment_record' | 'note';
  label: string;
  uploadedBy: 'customer' | 'provider' | 'system';
  uploadedAt: Date;
}

export type DisputeResolutionAction =
  | 'refund_full'
  | 'refund_partial'
  | 'release_to_provider'
  | 'reject';

export type DisputeCaseStatus = 'open' | 'in_review' | 'resolved' | 'rejected' | 'withdrawn';

export interface DisputeCase {
  id: string;
  jobId: string;
  country: string;
  customerId: string;
  customerName: string;
  providerId: string;
  providerName: string;
  reasonKey: string;
  status: DisputeCaseStatus;
  openedAt: Date;
  /** Who opened it: a stalled job's review is opened by staff, who may not decide it (OD-77). */
  openedById?: string;
  assignedToAdminId?: string;
  evidence: DisputeEvidenceRef[];
  /**
   * The job's part of the payment that is held (never "escrow", ADR-0002): the price less any
   * promo, without the customer's service charge. Input to the resolution quote.
   */
  heldAmount: Money;
  resolution?: DisputeResolutionRecord;
  /** What the opener wrote. */
  description?: string;
  /** When the dispute team owes an answer. */
  slaDueAt?: Date;
  /** Each side's evidence window; an officer's question reopens one side's. */
  customerEvidenceDueAt?: Date;
  providerEvidenceDueAt?: Date;
}

/** Who a dispute officer found at fault; it decides how much service charge goes back. */
export type DisputeFault = 'customer' | 'provider' | 'platform' | 'none';

/** One evidence item as an officer sees it (`dispute_evidence_list`): both sides and staff. */
export interface DisputeEvidenceItem {
  id: string;
  party: 'customer' | 'provider' | 'staff';
  /** photo | receipt | message_range | location_range | call_record | pin_log | note */
  kind: string;
  note?: string;
  createdAt: Date;
  /** Read with disputeRepository.openFile; undefined where the entry has no file. */
  file?: StoredFile;
}

/** Where a file lies: a private bucket, and its path there. */
export interface StoredFile {
  bucket: string;
  path: string;
}

/** A photo the provider took on the job (`proofs`). */
export interface DisputeProofPhoto {
  id: string;
  kind: string;
  capturedAt?: Date;
  file?: StoredFile;
}

/** A question an officer asked one side. */
export interface DisputeInfoRequestAdmin {
  id: string;
  party: 'customer' | 'provider';
  message: string;
  dueAt?: Date;
  createdAt: Date;
}

/** A staff-only note on the case: never shown to either side. */
export interface DisputeStaffNote {
  kind: string;
  note: string;
  authorId?: string;
  createdAt: Date;
}

/**
 * `dispute_case_facts`: what the platform itself recorded about the job, for the officer. The
 * shape grows with the backend, so the sections stay loosely typed and the screen renders the
 * keys it knows and skips the rest.
 */
export interface DisputeCaseFacts {
  sections: Record<string, Record<string, unknown> | unknown[]>;
  infoRequests: DisputeInfoRequestAdmin[];
  staffNotes: DisputeStaffNote[];
}

/** One side's record across their OTHER disputes (`dispute_party_history`). */
export interface DisputePartyRecord {
  jobsCompleted: number;
  disputesOpened: number;
  /** Disputes the other side opened against them. */
  disputesAgainst: number;
  /** Disputes staff opened on their jobs; undefined before the backend sends it. */
  disputesOpenedByStaff?: number;
  faultsFound: number;
  refundsTotal: Money;
  /** Resolution key → count. */
  outcomes: Record<string, number>;
}

export interface DisputePartyHistory {
  customer: DisputePartyRecord;
  provider: DisputePartyRecord;
}

/**
 * Server-computed resolution quote (`dispute_resolution_quote`): the admin picks an action (and
 * for partial refunds a percentage), the server returns exact amounts.
 *
 * The decision is in the job's terms and the customer's refund is not. The customer paid the
 * price (less any promo) plus a service charge, and a refund of part of the job's payment takes
 * the same share of the charge back with it (ADR-0040). So there are two refund figures, and
 * they must never be swapped:
 *  - `jobRefund` is the decision: what `resolve_dispute` takes as `p_refund_minor`, and what
 *    the provider is told.
 *  - `customerRefund` is what the customer is paid back: `jobRefund` plus
 *    `serviceChargeRefund`, as the server added them.
 */
export interface DisputeResolutionQuote {
  action: DisputeResolutionAction;
  /** The job's part of the payment that is held: the price less any promo, no service charge. */
  heldForJob: Money;
  /** The decision in the job's terms, passed to resolve_dispute. Not what the customer receives. */
  jobRefund: Money;
  /** The share of the customer's service charge that goes back with `jobRefund`. */
  serviceChargeRefund: Money;
  /** What the customer receives: `jobRefund` plus `serviceChargeRefund`. */
  customerRefund: Money;
  /** What the provider is owed on what is kept, after commission and any fee they bear. */
  releaseToProvider: Money;
  /** The platform's commission on what is kept, taken from the provider's side. */
  commission: Money;
  /** The customer's service charge the platform keeps. */
  serviceChargeKept: Money;
  /** The promo the platform funds on what is kept. */
  promoFunded: Money;
  /** A collection fee the provider bears under the legacy terms; zero when the platform bears fees. */
  providerGatewayFee: Money;
}

/** A decided dispute as the server recorded it. The split itself is in the ledger. */
export interface DisputeResolutionRecord {
  action: DisputeResolutionAction;
  /** The decision in the job's terms (`disputes.refund_minor`). Not what the customer received. */
  jobRefund: Money;
  /**
   * The refund the resolution created for the customer, service charge share included, and how
   * far it has got at the gateway. Absent when nothing was refunded.
   */
  customerRefund?: { amount: Money; status: 'pending' | 'succeeded' | 'failed' };
  /** Who was found at fault; undefined on decisions made before fault was recorded. */
  fault?: DisputeFault;
  /** The reason both sides read. */
  partyReason?: string;
  byAdminId: string;
  at: Date;
}

// ---------------------------------------------------------------------------
// Support tickets
// ---------------------------------------------------------------------------

export interface SupportTicketMessage {
  id: string;
  author: 'customer' | 'agent' | 'ai';
  body: string;
  at: Date;
}

export interface SupportTicketAdmin {
  id: string;
  userId: string;
  userName: string;
  country: string;
  subject: string;
  /** The errand it names, which is what lets support read that errand's chat. */
  jobId?: string;
  /** Who it is waiting for: nobody has answered yet, us, the customer, or it is over. */
  status: 'open' | 'waiting_on_support' | 'waiting_on_user' | 'closed';
  priority: 'low' | 'normal' | 'high';
  assignedToAdminId?: string;
  createdAt: Date;
  /** The last thing that happened to it, a customer's reply included. */
  updatedAt: Date;
  /** Read with one ticket, not with the list. */
  messages: SupportTicketMessage[];
}

// ---------------------------------------------------------------------------
// SOS operations
// ---------------------------------------------------------------------------

/** `sos_status` one to one, except that `open` reads as active. */
export type SosStatus = 'active' | 'acknowledged' | 'dispatched' | 'resolved' | 'false_alarm';

/** A live feed's subscription: `live` once joined; `offline` after a refusal, a timeout or a drop. */
export type FeedState = 'live' | 'offline';

/** The server records no time or accuracy for the point, so neither is shown or guessed. */
export interface SosLocationPing {
  point: GeoPoint;
}

/** One entry of a country pack's `client.emergency_numbers`. */
export interface SosEmergencyNumber {
  /** The pack's label key, for example `emergencyGeneral`. */
  labelKey: string;
  number: string;
}

/**
 * An alert as the queue shows it. It never carries the raiser's phone number: staff fetch that
 * on demand with sos_contact_phone, which records each look.
 */
export interface SosAlertAdmin {
  id: string;
  jobId: string;
  country: string;
  /** Which side of the job raised it; absent when the alert names no job. */
  triggeredBy?: 'customer' | 'provider';
  userName: string;
  status: SosStatus;
  triggeredAt: Date;
  acknowledgedByAdminId?: string;
  acknowledgedAt?: Date;
  /** Set when nobody acknowledged it in time. */
  escalatedAt?: Date;
  resolvedAt?: Date;
  /** Every note staff added, oldest first, one after another. The raiser can read them. */
  resolutionNote?: string;
  /** The one point sent with the alert, if any. Nothing updates it afterwards. */
  location?: SosLocationPing;
}

// ---------------------------------------------------------------------------
// Risk & fraud
// ---------------------------------------------------------------------------

export type RiskCaseKind =
  | 'payment_fraud'
  | 'account_takeover'
  | 'collusion'
  | 'incentive_abuse'
  | 'identity_mismatch'
  // The backend's rule keys (supabase/migrations/*_risk.sql).
  | 'cancellation_abuse'
  | 'device_integrity_failed'
  | 'mock_location'
  | 'offer_velocity'
  | 'payment_chargeback'
  | 'payout_account_reuse'
  | 'request_velocity'
  | 'self_dealing_device'
  | 'referral_shared_device'
  | 'referral_velocity'
  | 'collusive_pair'
  | 'device_reuse'
  | 'meet_hold_evasion'
  | 'meet_photo_reuse'
  | 'meet_photo_reused';

export interface RiskCase {
  id: string;
  kind: RiskCaseKind;
  country: string;
  subjectUserId: string;
  subjectName: string;
  signals: string[];
  status: 'open' | 'reviewed' | 'escalated';
  openedAt: Date;
  reviewedByAdminId?: string;
}

// ---------------------------------------------------------------------------
// Config (feature flags / country packs / commissions) with approval flow
// ---------------------------------------------------------------------------

export interface FeatureFlag {
  key: string;
  description: string;
  enabled: boolean;
  /** Countries where enabled (empty = global). */
  countries: string[];
}

export interface CountryPackConfig {
  country: string;
  currency: string;
  live: boolean;
  categories: string[];
  supportPhone: string;
}

export interface CommissionConfig {
  country: string;
  /** Basis points (1250 = 12.5%). */
  rateBps: number;
  effectiveFrom: Date;
}

export type ConfigChangeStatus = 'proposed' | 'approved' | 'rejected';

export interface ConfigChange {
  id: string;
  target:
    | 'feature_flag'
    | 'country_pack'
    | 'commission'
    | 'remote_config'
    | 'referral_campaign'
    | 'admin_user'
    | 'promo_code';
  targetKey: string;
  /** Human-readable summary of the proposed value(s). */
  summary: string;
  proposedValue: Record<string, unknown>;
  proposedByAdminId: string;
  proposedAt: Date;
  status: ConfigChangeStatus;
  decidedByAdminId?: string;
  decidedAt?: Date;
  /** How many people besides the proposer have to approve it, and who has. */
  approvalsRequired?: number;
  approverIds?: string[];
}

// ---------------------------------------------------------------------------
// Analytics
// ---------------------------------------------------------------------------

export type AnalyticsMetric =
  | 'gmv'
  | 'jobs_completed'
  | 'dispute_rate'
  | 'offer_acceptance_rate';

export interface AnalyticsPoint {
  date: string; // ISO yyyy-mm-dd
  /** Minor units of the series' currency for gmv, a percentage for a rate, else a count. */
  value: number;
}

export interface AnalyticsSeries {
  metric: AnalyticsMetric;
  country: string;
  currency: string;
  points: AnalyticsPoint[];
}

// ---------------------------------------------------------------------------
// Audit log
// ---------------------------------------------------------------------------

export interface AuditLogEntry {
  id: string;
  actorAdminId: string;
  actorName: string;
  action: string;
  target: string;
  reason?: string;
  at: Date;
}

// ---------------------------------------------------------------------------
// AI Admin Assistant (read-only)
// ---------------------------------------------------------------------------

export interface AiProposedAction {
  /** Deep-link target inside the console, e.g. '/disputes/disp-1'. */
  module: string;
  targetId?: string;
  label: string;
  rationale: string;
}

export interface AiAdminMessage {
  id: string;
  role: 'admin' | 'assistant';
  body: string;
  at: Date;
  /** Assistant-only: cards linking to modules. Never mutates anything. */
  proposedActions?: AiProposedAction[];
}

// ---------------------------------------------------------------------------
// Service catalogue and Ask Suskii usage (2026-11-03)
// ---------------------------------------------------------------------------

/** One service in `admin_service_catalogue()`, active or not, with what points at it. */
export interface CatalogueService {
  id: string;
  key: string;
  active: boolean;
  /** Language code -> name. English is always present. */
  displayNames: Record<string, string>;
  descriptions: Record<string, string>;
  iconKey: string;
  requiresVehicle: boolean;
  allowsCustom: boolean;
  sortOrder: number;
  requestCount: number;
  openRequestCount: number;
  providerCount: number;
  updatedAt: Date;
}

export interface ServiceInput {
  key: string;
  displayNames: Record<string, string>;
  descriptions: Record<string, string>;
  iconKey?: string;
  requiresVehicle?: boolean;
}

export interface AiUsageTotals {
  requests: number;
  completed: number;
  failed: number;
  released: number;
  tokensIn: number;
  tokensOut: number;
  tokensThought: number;
  /** Estimated, in millionths of a US dollar. */
  costMicros: number;
  users: number;
  avgCostPerUserMicros: number;
}

export interface AiUsageDay {
  day: string;
  requests: number;
  failed: number;
  tokensIn: number;
  tokensOut: number;
  costMicros: number;
  users: number;
}

export interface AiUsageModel {
  modelId: string;
  location: string | null;
  requests: number;
  tokensIn: number;
  tokensOut: number;
  costMicros: number;
}

export interface AiBudget {
  dailyMicros: number;
  monthlyMicros: number;
  spentTodayMicros: number;
  spentThisMonthMicros: number;
  dayExceeded: boolean;
  monthExceeded: boolean;
  dayResetsAt: Date;
  monthResetsAt: Date;
}

export interface AiUsageSummary {
  from: string;
  to: string;
  totals: AiUsageTotals;
  byDay: AiUsageDay[];
  byModel: AiUsageModel[];
  budget: AiBudget;
  /** The `concierge.text` switch, platform-wide. */
  enabled: boolean;
  /** Allowance per tier; `free` is everybody without an override. */
  tiers: Record<string, { daily: number; monthly: number }>;
  pricingVerifiedAt?: string;
}

export interface AiUserUsage {
  userId: string;
  displayName: string;
  countryCode: string;
  requests: number;
  failed: number;
  tokens: number;
  costMicros: number;
  usedToday: number;
  dailyLimit: number;
  usedThisMonth: number;
  monthlyLimit: number;
  credits: number;
  suspendedUntil?: Date;
  overrideExpiresAt?: Date;
}


// ---------------------------------------------------------------------------
// Onboarding (admin-onboard Edge Function, 20261210170100)
// ---------------------------------------------------------------------------

/** public.business_type; the ordered list for forms is BUSINESS_TYPES in src/lib/onboarding.ts. */
export type BusinessType =
  | 'limited_company'
  | 'public_company'
  | 'sole_proprietorship'
  | 'partnership'
  | 'ngo'
  | 'government'
  | 'other';
export type OnboardingAccountKind = 'individual' | 'business';
export type OnboardingPurpose = 'customer' | 'provider';

/** A country an admin may open accounts in: beta or live only. */
export interface OnboardingCountry {
  code: string;
  name: string;
  status: 'beta' | 'live';
}

/** The admin-onboard request body, already validated (see src/lib/onboarding.ts). */
export interface OnboardingPayload {
  account_kind: OnboardingAccountKind;
  purpose: OnboardingPurpose;
  country_code: string;
  full_name: string;
  email?: string;
  phone?: string;
  legal_name?: string;
  registration_number?: string;
  business_type?: BusinessType;
  tax_id?: string;
  industry?: string;
  address_line?: string;
  city?: string;
  state_region?: string;
  contact_email?: string;
  contact_phone?: string;
}

export interface OnboardingResult {
  userId: string;
  organizationId: string | null;
}

/** A row of admin_onboardings_list. */
export interface OnboardingRecord {
  id: string;
  userId: string;
  displayName: string;
  email?: string;
  /**
   * Masked as admin_onboardings_list returns it (OD-79): the calling code and the last four
   * digits, `+234••••••6543`. The whole number is for the SOS desk alone.
   */
  phone?: string;
  accountKind: OnboardingAccountKind;
  purpose: OnboardingPurpose;
  organizationId?: string;
  legalName?: string;
  country: string;
  onboardedByName: string;
  createdAt: Date;
}

/** admin_business_profile: what an officer reads before deciding a business. */
export interface BusinessProfile {
  organizationId: string;
  legalName: string;
  country: string;
  businessType?: BusinessType;
  registrationMasked?: string;
  taxIdMasked?: string;
  industry?: string;
  addressLine?: string;
  city?: string;
  stateRegion?: string;
  contactEmail?: string;
  contactPhone?: string;
  isCustomer: boolean;
  isProvider: boolean;
  verificationStatus: string;
  suspendedUntil?: Date;
  createdAt: Date;
  onboardedByAdmin: boolean;
  ownerName?: string;
  memberCount: number;
}
