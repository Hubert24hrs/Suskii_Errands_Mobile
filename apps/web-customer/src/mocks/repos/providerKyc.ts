// A provider's set-up and documents on the mock. The ID follows the server's rules and refusals, their
// order included (20261230210100_id_in_one_call.sql), as the Dart mock does
// (packages/suskii_data/lib/src/mock/mock_repositories.dart).

import { ID_TYPES_WITH_ISSUING_COUNTRY, idTypeNeedsPhoto } from '../../lib/idTypes';
import { countryByCode } from '../../lib/issuingCountries';
import { AppError, ErrorCodes } from '../errors';
import type { MockBehavior } from '../behavior';
import type { MockDatabase } from '../fixtures';
import {
  simulateIdNumber,
  simulateIdRegister,
  simulateIdType,
  simulateIsProviderAge,
  simulateLegalName,
  type MockIdentityDocument,
} from '../identityRules';
import type {
  IdentityInput,
  KycStep,
  KycStepInput,
  KycStepKind,
  KycStepStatus,
  PayoutAccountResult,
  ProviderKycProfile,
  ProviderOnboardingInput,
  ProviderStatus,
  VerificationStatus,
} from '../types';
import { MockRepo } from './base';

// The face check waits for its vendor, so the server asks nobody for it.
const KYC_STEPS: readonly KycStepKind[] = [
  'government_id',
  'id_document_capture',
  'police_clearance',
  'address',
  'guarantor',
  'payout_account',
  'vehicle_documents',
  'credentials',
];

/** What Nigeria and Rwanda ask for (ADR-0063). */
const REQUIRED_STEPS = new Set<KycStepKind>(['government_id', 'id_document_capture']);

/** `limits.id_submissions_per_day`, without a row for it. */
const ID_FORMS_A_DAY = 10;

type SentId = Pick<MockIdentityDocument, 'idType' | 'number' | 'issuingCountry' | 'issuingCountryGiven'>;

const invalid = (details?: string) => new AppError(ErrorCodes.invalidArgument, { details });

/** `private.provider_status`, for somebody who has begun. */
function providerStatusOf(standing: VerificationStatus): ProviderStatus {
  switch (standing) {
    case 'verified':
      return 'approved';
    case 'rejected':
    case 'suspended':
      return standing;
    case 'in_review':
      return 'pending_approval';
    default:
      return 'pending_verification';
  }
}

export class MockProviderKycRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private profile(): ProviderKycProfile {
    const me = this.currentUser.id;
    return (this.db.kycProfiles[me] ??= {
      userId: me,
      kind: 'individual',
      serviceCategoryIds: [],
      serviceAreaIds: [],
      overallStatus: 'not_started',
      steps: KYC_STEPS.map((kind) => ({
        kind,
        status: 'not_started',
        required: REQUIRED_STEPS.has(kind),
        attemptCount: 0,
      })),
    });
  }

  async getKycProfile(): Promise<ProviderKycProfile> {
    await this.gate();
    return this.profile();
  }

  async saveOnboarding(input: ProviderOnboardingInput, idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    return this.idempotent('saveOnboarding', idempotencyKey, JSON.stringify(input), () => {
      if (input.serviceCategoryIds.length === 0) throw new AppError(ErrorCodes.invalidArgument);
      const codes = new Set(
        (this.db.countryPacks[this.currentUser.countryCode]?.serviceAreas ?? []).map((a) => a.code),
      );
      if (input.serviceAreaIds.some((code) => !codes.has(code))) {
        throw new AppError(ErrorCodes.cityNotFound);
      }
      const known = new Set(this.db.categories.map((c) => c.id));
      if (input.serviceCategoryIds.some((id) => !known.has(id))) throw new AppError(ErrorCodes.categoryNotFound);
      const saved = this.profile();
      const updated: ProviderKycProfile = {
        ...saved,
        serviceCategoryIds: [...input.serviceCategoryIds],
        serviceAreaIds: [...input.serviceAreaIds],
      };
      this.db.kycProfiles[updated.userId] = updated;
      const me = this.currentUser;
      if (me.providerVerification === 'unverified') {
        this.db.users[me.id] = { ...me, providerStatus: 'pending_verification' };
      }
      // As the server: the services and areas are written by then, no vehicle leaves the old one,
      // and an approved provider's is not theirs to change.
      if (input.vehicleType === undefined || input.vehicleType === saved.vehicleType) return updated;
      if (saved.overallStatus === 'verified') throw new AppError(ErrorCodes.invalidArgument);
      return (this.db.kycProfiles[updated.userId] = { ...updated, vehicleType: input.vehicleType });
    });
  }

  /** `submit_identity`: both halves are taken or neither. */
  async submitIdentity(input: IdentityInput, idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    // Looked at before the key is.
    const id = this.checkId(input.idType, input.idNumber, input.issuingCountry);
    const { photoPath, firstName, lastName, dateOfBirth } = input;
    const asked = [...this.contentsOf(id), photoPath, firstName, lastName, dateOfBirth];
    await this.idempotent('submit_identity', idempotencyKey, JSON.stringify(asked), () => {
      this.checkFormsToday();
      const details = this.behavior.idDetailsAsked ? this.checkDetails(input) : undefined;
      const photoStays = this.photoStaysFor(id.idType);
      if (photoPath !== undefined) this.checkUpload(photoPath);
      else if (!photoStays && this.needsPhoto(id.idType)) throw invalid('photo_path');
      if (this.step('government_id').status === 'verified' && this.step('id_document_capture').status === 'verified') {
        throw new AppError(ErrorCodes.kycStepInvalid);
      }
      const number = this.fileNumber(id, details);
      // The photo that is on file and good, sent again, stays as it is.
      const same = photoStays && photoPath === this.db.idPhotoFiles[this.currentUser.id];
      const photo = photoPath === undefined || same ? undefined : this.filePhoto(photoPath);
      this.formTaken([number, photo]);
      return true;
    });
    return this.profile();
  }

  async submitStep(input: KycStepInput, idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    if (input.kind === 'government_id') return this.submitIdNumber(input.idType, input.idNumber, idempotencyKey);
    if (input.kind === 'id_document_capture') return this.submitIdPhoto(input.uploadRef, idempotencyKey);
    return this.idempotent(`submitKycStep:${input.kind}`, idempotencyKey, JSON.stringify(input), () => {
      if (input.kind === 'provider_facial' && this.behavior.failLiveness) {
        throw new AppError(ErrorCodes.verificationFailed);
      }
      return this.file([this.sentNow(this.step(input.kind))]);
    });
  }

  /** The number alone, as `submit_identity_document` takes it. It asks for no photo, also not for another
   * kind of ID than the one on file. */
  private async submitIdNumber(idType: string, idNumber: string, idempotencyKey: string) {
    const id = this.checkId(idType, idNumber);
    await this.idempotent('submit_identity_document', idempotencyKey, JSON.stringify(this.contentsOf(id)), () => {
      this.checkFormsToday();
      this.formTaken([this.fileNumber(id)]);
      return true;
    });
    return this.profile();
  }

  /** The photo alone, as `submit_kyc_step` takes it: at any time, and it counts as no form. */
  private async submitIdPhoto(path: string, idempotencyKey: string) {
    await this.idempotent('submit_kyc_step', idempotencyKey, path, () => {
      this.checkUpload(path);
      this.file([this.filePhoto(path)]);
      return true;
    });
    return this.profile();
  }

  /** What a repeat of the same form is recognised by. */
  private contentsOf = (id: SentId) => [id.idType, id.number, id.issuingCountryGiven ? id.issuingCountry : null];

  private get pack() {
    return this.db.countryPacks[this.currentUser.countryCode];
  }

  /** `private.check_id_number`: a refusal names the answer that is wrong. */
  private checkId(idType: string, idNumber: string, issuingCountry?: string): SentId {
    const country = this.currentUser.countryCode;
    if (country === '') throw new AppError(ErrorCodes.profileNotFound);
    const kind = simulateIdType(this.pack, idType);
    if (kind === undefined) throw invalid('id_type');
    const named = (issuingCountry ?? '').trim().toUpperCase();
    const given = named !== '' && ID_TYPES_WITH_ISSUING_COUNTRY.includes(kind);
    if (given && countryByCode(named) === undefined) throw invalid('issuing_country');
    const issuer = given ? named : country;
    const number = simulateIdNumber(issuer, kind, idNumber);
    if (number === undefined) throw invalid('id_number');
    return { idType: kind, number, issuingCountry: issuer, issuingCountryGiven: given };
  }

  /** `private.check_id_details`. */
  private checkDetails(input: IdentityInput): NonNullable<MockIdentityDocument['details']> {
    const firstName = simulateLegalName(input.firstName);
    if (firstName === undefined) throw invalid('first_name');
    const lastName = simulateLegalName(input.lastName);
    if (lastName === undefined) throw invalid('last_name');
    const born = input.dateOfBirth;
    if (born === undefined || !simulateIsProviderAge(born, this.today)) throw invalid('date_of_birth');
    return { firstName, lastName, dateOfBirth: born };
  }

  private get today(): string {
    return this.now().toISOString().slice(0, 10);
  }

  /** `private.check_kyc_files`: a file of the person's own that is there. */
  private checkUpload(path: string): void {
    if (path.split('/')[0] !== this.currentUser.id) throw invalid();
    if (!this.db.uploads.has(path)) throw new AppError(ErrorCodes.uploadNotFound);
  }

  private get formsKey(): string {
    return `${this.currentUser.id} ${this.today}`;
  }

  private checkFormsToday(): void {
    if ((this.db.idFormsTaken[this.formsKey] ?? 0) >= ID_FORMS_A_DAY) throw new AppError(ErrorCodes.rateLimited);
  }

  private formTaken(changed: (KycStep | undefined)[]): void {
    this.db.idFormsTaken[this.formsKey] = (this.db.idFormsTaken[this.formsKey] ?? 0) + 1;
    this.file(changed.filter((step): step is KycStep => step !== undefined));
  }

  /** Whether a kind of ID has a photo. No server takes one without it yet, so a pack that says so
   * (`id_type_details`) is ahead of it. */
  private needsPhoto(idType: string | undefined): boolean {
    return idType === undefined || idTypeNeedsPhoto(this.pack, idType);
  }

  private step(kind: KycStepKind): KycStep {
    const none: KycStep = { kind, status: 'not_started', required: false, attemptCount: 0 };
    return this.profile().steps.find((step) => step.kind === kind) ?? none;
  }

  /** The kind of ID whose number is on file. One that was refused or never sent is not. */
  private get kindOnFile(): string | undefined {
    const { status, idType } = this.step('government_id');
    return status === 'not_started' || status === 'rejected' ? undefined : idType;
  }

  /** Whether the photo on file is good for an ID of this kind, so that the number can come without one.
   * While a number is on file, the photo is the photo of that kind of ID. */
  private photoStaysFor(idType: string): boolean {
    const { status } = this.step('id_document_capture');
    return (
      (status === 'in_review' || status === 'verified') &&
      this.db.idPhotoFiles[this.currentUser.id] !== null &&
      (this.step('government_id').status === 'verified' || [undefined, idType].includes(this.kindOnFile))
    );
  }

  /** `private.store_id_number`: puts the number on file, and answers the step as it is then, or undefined
   * when nothing about it is new to an officer. */
  private fileNumber(id: SentId, details?: MockIdentityDocument['details']): KycStep | undefined {
    const step = this.step('government_id');
    const me = this.currentUser.id;
    const country = this.currentUser.countryCode;
    const registerOf = (d: SentId) => simulateIdRegister(d.issuingCountry, d.idType);
    const sameNumber = (d: MockIdentityDocument) => d.number === id.number && registerOf(d) === registerOf(id);
    // One ID, one account. Where only one of the two names a country, the countries of the two accounts
    // count.
    const sameId = (holder: string, d: MockIdentityDocument) =>
      sameNumber(d) &&
      (d.issuingCountry === id.issuingCountry ||
        (d.issuingCountryGiven !== id.issuingCountryGiven &&
          (d.accountCountry === country || this.db.users[holder]?.countryCode === country)));
    const others = Object.entries(this.db.identityDocuments).filter(([holder]) => holder !== me);

    const approved = step.status === 'verified';
    const onFile = this.kindOnFile === undefined ? undefined : this.db.identityDocuments[me];
    const mine = onFile !== undefined && sameId(me, onFile) ? onFile : undefined;
    // An approved number stays. The answer is the same whether somebody else has the number that was sent
    // or nobody.
    if (approved && mine === undefined) throw new AppError(ErrorCodes.kycStepInvalid);
    if (mine === undefined && others.some(([holder, d]) => sameId(holder, d))) {
      throw new AppError(ErrorCodes.identityAlreadyRegistered);
    }
    const renamed =
      mine !== undefined && details !== undefined && JSON.stringify(mine.details) !== JSON.stringify(details);
    if (approved && (mine?.idType !== id.idType || (renamed && mine?.details !== undefined))) {
      throw new AppError(ErrorCodes.kycStepInvalid);
    }

    const named = id.issuingCountryGiven && !approved;
    const kept: MockIdentityDocument = {
      idType: id.idType,
      number: id.number,
      issuingCountry: mine === undefined || named ? id.issuingCountry : mine.issuingCountry,
      issuingCountryGiven: named || (mine?.issuingCountryGiven ?? false),
      accountCountry: mine?.accountCountry ?? country,
      details: approved ? mine?.details : (details ?? mine?.details),
    };
    // Somebody else's, under the country that was named just now.
    if (others.some(([, d]) => sameNumber(d) && d.issuingCountry === kept.issuingCountry)) {
      throw new AppError(ErrorCodes.identityAlreadyRegistered);
    }
    this.db.identityDocuments[me] = kept;

    const waits = step.status === 'in_review' || step.status === 'in_progress';
    const unchanged =
      mine !== undefined && mine.idType === kept.idType && mine.issuingCountry === kept.issuingCountry && !renamed;
    return approved || (waits && unchanged) ? undefined : { ...this.sentNow(step), idType: kept.idType };
  }

  /** `private.store_kyc_files`, for the photo of the ID. */
  private filePhoto(path: string): KycStep {
    this.db.idPhotoFiles[this.currentUser.id] = path;
    return this.sentNow(this.step('id_document_capture'));
  }

  private sentNow(step: KycStep): KycStep {
    return {
      ...step,
      status: 'in_review',
      attemptCount: step.attemptCount + 1,
      submittedAt: this.now(),
      reviewedAt: undefined,
      rejectionReasonKey: undefined,
    };
  }

  /** Files what was sent. A refused or lapsed standing is worked out again
   * (`private.refresh_refused_verification`). */
  private file(changed: KycStep[]): ProviderKycProfile {
    const updated = this.replace(changed);
    const standing = this.currentUser.providerVerification;
    return standing === 'rejected' || standing === 'expired' ? this.refreshStanding() : updated;
  }

  private replace(changed: KycStep[]): ProviderKycProfile {
    const profile = this.profile();
    const steps = profile.steps.map((step) => changed.find((c) => c.kind === step.kind) ?? step);
    const photo = steps.find((step) => step.kind === 'id_document_capture')?.status;
    const photoThere = photo === undefined || photo === 'in_review' || photo === 'verified';
    return this.store({
      ...profile,
      // A number is with an officer only while its photo is there. Until then it reads in progress, as
      // `get_my_kyc_profile` answers.
      steps: steps.map((step) =>
        step.kind === 'government_id' && (step.status === 'in_review' || step.status === 'in_progress')
          ? { ...step, status: photoThere || !this.needsPhoto(step.idType) ? 'in_review' : 'in_progress' }
          : step,
      ),
    });
  }

  /** The overall status is the account's standing in the words of a step, as
   * `kycOverallFromProfileRows` reads it. */
  private store(profile: ProviderKycProfile): ProviderKycProfile {
    const standing = this.currentUser.providerVerification;
    const overallStatus = ((): KycStepStatus => {
      if (standing === 'verified' || standing === 'rejected' || standing === 'expired' || standing === 'in_review') {
        return standing;
      }
      if (standing === 'pending') return profile.submittedForReviewAt ? 'in_review' : 'in_progress';
      return profile.steps.every((step) => step.status === 'not_started') ? 'not_started' : 'in_progress';
    })();
    return (this.db.kycProfiles[profile.userId] = { ...profile, overallStatus });
  }

  /** `private.refresh_verification`, from the steps the country asks for. */
  private refreshStanding(): ProviderKycProfile {
    const profile = this.profile();
    const asked = profile.steps.filter((step) => step.required).map((step) => step.status);
    const standing = ((): VerificationStatus => {
      if (asked.includes('expired')) return 'expired';
      if (asked.every((status) => status === 'verified')) return 'verified';
      if (asked.includes('rejected')) return 'rejected';
      const answered = asked.every((status) => ['in_progress', 'in_review', 'verified'].includes(status));
      if (answered && asked.includes('in_review')) return 'in_review';
      return asked.some((status) => status !== 'not_started') ? 'pending' : 'unverified';
    })();
    const user = this.currentUser;
    this.db.users[user.id] = {
      ...user,
      providerVerification: standing,
      providerStatus: providerStatusOf(standing),
    };
    return this.store(profile);
  }

  /**
   * What staff do with a step of the signed-in person, for tests: approve it, refuse it or take its
   * approval back with a reason, or find that it ran out. A refused ID number goes off file together with
   * its kind, and the account's standing follows.
   */
  decideStep(kind: KycStepKind, outcome: 'verified' | 'rejected' | 'expired', reasonKey?: string): ProviderKycProfile {
    const step = this.step(kind);
    if (outcome === 'verified' && step.status === 'in_progress') {
      // There is no photo to hold the number against.
      throw new AppError(ErrorCodes.kycIncomplete);
    }
    const refused = outcome === 'rejected';
    if (refused && kind === 'government_id') delete this.db.identityDocuments[this.currentUser.id];
    this.replace([
      {
        ...step,
        status: outcome,
        reviewedAt: this.now(),
        rejectionReasonKey: refused ? reasonKey : undefined,
        idType: refused ? undefined : step.idType,
      },
    ]);
    return this.refreshStanding();
  }

  /** The name lookup is the gateway's, server-side; the mock answers with the verified name. */
  async resolvePayoutAccount(input: { bankCode: string; accountNumber: string }): Promise<PayoutAccountResult> {
    await this.gate();
    if (!/^\d{10}$/.test(input.accountNumber)) throw new AppError(ErrorCodes.invalidArgument);
    return {
      bankCode: input.bankCode,
      maskedAccountNumber: `••••••${input.accountNumber.slice(-4)}`,
      resolvedName: this.currentUser.displayName.toUpperCase(),
      nameMatch: true,
    };
  }

  /** `submit_kyc_for_review`. It decides nothing, and works the standing out again. */
  async submitForReview(idempotencyKey: string): Promise<ProviderKycProfile> {
    await this.gate();
    await this.idempotent('submit_kyc_for_review', idempotencyKey, '', () => {
      const profile = this.profile();
      const answered: readonly KycStepStatus[] = ['in_progress', 'in_review', 'verified'];
      const missing = profile.steps.filter((step) => step.required && !answered.includes(step.status));
      if (missing.length > 0) {
        throw new AppError(ErrorCodes.kycIncomplete, { details: missing.map(({ kind }) => kind).join(',') });
      }
      this.db.kycProfiles[profile.userId] = { ...profile, submittedForReviewAt: this.now() };
      this.refreshStanding();
      return true;
    });
    return this.profile();
  }
}
