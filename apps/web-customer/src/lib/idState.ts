// What is true about somebody's ID, as one thing: what they read about it, and what they can still
// send. The server knows it as two steps, the number (`government_id`) and the photo of it
// (`id_document_capture`).
//
// It is the app's table (packages/suskii_domain/lib/src/entities/id_state.dart). Both are held
// against one list of cases, the one in the app's test (tests/idState.test.mjs).

import type {
  CountryPack,
  KycStep,
  KycStepKind,
  KycStepStatus,
  ProviderKycProfile,
} from '@/mocks/types';
import { idTypeNeedsPhoto } from './idTypes';

/** How far an ID has come. */
export type IdStage =
  /** Neither half is on file. */
  | 'notStarted'
  /** The number is on file and waits for its photo. No officer looks at it before that. */
  | 'photoMissing'
  /** A photo is on file and the number was never sent. */
  | 'numberMissing'
  /** Nothing is left to send: an officer has at least one half to look at and the other is not
   * refused. */
  | 'waiting'
  /** The number was refused. A photo that waits or is approved stays, unless the reason asks for a
   * new one. */
  | 'numberRefused'
  /** The photo was refused. A number that waits or is approved stays, unless the ID has run out: the
   * next one may have another number. */
  | 'photoRefused'
  | 'bothRefused'
  | 'verified'
  /** A half that was approved has run out. */
  | 'expired';

/** The call that sends what is still wanted. */
export type IdSending =
  | 'nothing'
  /** The whole form: `submit_identity` with a photo. */
  | 'numberAndPhoto'
  /** `submit_identity` without a photo: the one on file stays. */
  | 'numberOnly'
  /** `submit_kyc_step` with the photo, for the number that is on file. */
  | 'photoOnly';

/** What the form does about the kind of ID. */
export type IdKindRule =
  /** Nothing is on file that says the kind, so the person chooses it. The server forgets the kind
   * together with a number it refuses. */
  | 'ask'
  /** The form starts with the kind on file, and the person may change it. */
  | 'known'
  /** The kind on file stays, also one the country no longer offers: a photo is the photo of that ID. */
  | 'fixed';

export interface IdState {
  stage: IdStage;
  sending: IdSending;
  kindRule: IdKindRule;
  /** The kind on file, in the pack's word for it. Missing with `ask`. It can be missing with `fixed`
   * too, for a number that waits or is approved and of which the server names no kind: the photo is
   * then asked for without one. */
  idType?: string;
  /** Why a half was refused, each a key of the dictionary. Missing for a half that is not refused. */
  numberReasonKey?: string;
  photoReasonKey?: string;
  /** Whether the person may take another ID instead of finishing this one: the whole form with a new
   * photo. An approved number cannot be changed. */
  anotherIdAllowed: boolean;
  /** The ID behind an approved number has run out. Its successor is sent as a photo as long as it
   * kept the number. One with a new number is refused until staff have taken the approval back, so
   * its holder has to write to them first. */
  newNumberNeedsStaff: boolean;
}

/** The two steps that make one ID where the country asks for both. */
export const ID_STEPS: readonly KycStepKind[] = ['government_id', 'id_document_capture'];

const RAN_OUT = 'kycRejectDocExpired';

/** The reasons whose words send the person for a new picture. An officer may give them for the number
 * as well. */
const WANT_NEW_PHOTO: readonly string[] = [RAN_OUT, 'kycRejectDocUnreadable'];

/** One half of the ID, as far as the table tells the statuses apart. */
type Half = 'none' | 'incomplete' | 'waiting' | 'approved' | 'refused' | 'expired';

function halfOf(status: KycStepStatus | undefined): Half {
  switch (status) {
    case 'in_review':
      return 'waiting';
    case 'verified':
      return 'approved';
    case 'rejected':
      return 'refused';
    case 'expired':
      return 'expired';
    default:
      return 'none';
  }
}

/**
 * What is true about somebody's ID, from its two steps. A step that is not listed counts as not
 * started. Pass `photoNeeded` false for a kind on file that goes without a picture
 * (`idTypeNeedsPhoto`).
 *
 * A photo on file can turn out to be a step without a file, which only the server knows. It then
 * answers a number sent alone with ERR_INVALID_ARGUMENT and the detail `photo_path`, and the form has
 * to ask for a photo after all.
 */
export function idStateOf({
  number,
  photo,
  photoNeeded = true,
}: {
  number: KycStep | undefined;
  photo: KycStep | undefined;
  photoNeeded?: boolean;
}): IdState {
  const onFile = number?.idType;
  // `in_progress` is the server's word for a number whose photo is missing. Without a kind there is no
  // number behind it.
  let numberHalf: Half =
    number?.status === 'in_progress' && onFile !== undefined ? 'incomplete' : halfOf(number?.status);
  let photoHalf = halfOf(photo?.status);
  if (!photoNeeded && onFile !== undefined) {
    if (numberHalf === 'incomplete') numberHalf = 'waiting';
    photoHalf = 'approved';
  }
  const photoRanOut =
    photoHalf === 'expired' || (photoHalf === 'refused' && photo?.rejectionReasonKey === RAN_OUT);

  const [stage, sending] = ((): [IdStage, IdSending] => {
    const photoStays = photoHalf === 'waiting' || photoHalf === 'approved';
    switch (numberHalf) {
      case 'expired':
        // Another ID was issued by now, so its photo is a new one too.
        return ['expired', 'numberAndPhoto'];
      case 'none':
        if (photoStays) return ['numberMissing', 'numberOnly'];
        if (photoHalf === 'refused') return ['photoRefused', 'numberAndPhoto'];
        return [photoHalf === 'expired' ? 'expired' : 'notStarted', 'numberAndPhoto'];
      case 'refused':
        if (photoStays && !WANT_NEW_PHOTO.includes(number?.rejectionReasonKey ?? '')) {
          return ['numberRefused', 'numberOnly'];
        }
        return [photoHalf === 'refused' ? 'bothRefused' : 'numberRefused', 'numberAndPhoto'];
    }
    // The number is on file from here on. While nobody has approved it, an ID that has run out is
    // followed by another one, with a number of its own.
    const rest = photoRanOut && numberHalf !== 'approved' ? 'numberAndPhoto' : 'photoOnly';
    if (photoHalf === 'refused') return ['photoRefused', rest];
    if (photoHalf === 'expired') return ['expired', rest];
    if (numberHalf === 'incomplete' || photoHalf === 'none') return ['photoMissing', 'photoOnly'];
    return [
      numberHalf === 'approved' && photoHalf === 'approved' ? 'verified' : 'waiting',
      'nothing',
    ];
  })();

  const kindRule = ((): IdKindRule => {
    if (sending === 'photoOnly' || sending === 'nothing') return 'fixed';
    const kept = ['incomplete', 'waiting', 'expired'].includes(numberHalf);
    return kept && onFile !== undefined ? 'known' : 'ask';
  })();

  return {
    stage,
    sending,
    kindRule,
    idType: kindRule === 'ask' ? undefined : onFile,
    numberReasonKey: numberHalf === 'refused' ? number?.rejectionReasonKey : undefined,
    photoReasonKey: photoHalf === 'refused' ? photo?.rejectionReasonKey : undefined,
    anotherIdAllowed:
      numberHalf !== 'approved' && (sending === 'numberOnly' || sending === 'photoOnly'),
    newNumberNeedsStaff: numberHalf === 'approved' && photoRanOut,
  };
}

/** The ID as one thing, or undefined where the country does not ask for both halves: whatever it does
 * ask for then keeps a place of its own. */
export function idState(
  profile: ProviderKycProfile,
  pack: CountryPack | undefined,
): IdState | undefined {
  const asked = (kind: KycStepKind) => profile.steps.find((s) => s.kind === kind && s.required);
  const number = asked('government_id');
  const photo = asked('id_document_capture');
  if (number === undefined || photo === undefined) return undefined;
  const photoNeeded = number.idType === undefined || idTypeNeedsPhoto(pack, number.idType);
  return idStateOf({ number, photo, photoNeeded });
}

const WAITS_FOR_THE_PERSON: readonly KycStepStatus[] = [
  'not_started',
  'consent_pending',
  'rejected',
  'expired',
];

/** What the person has to send next, in the order of the server's list, or undefined once staff have
 * everything the country asks for. An ID that is sent in one form counts once, as `government_id`. */
export function nextToSend(
  profile: ProviderKycProfile,
  pack: CountryPack | undefined,
): KycStepKind | undefined {
  const id = idState(profile, pack);
  for (const step of profile.steps) {
    if (!step.required) continue;
    if (id !== undefined && ID_STEPS.includes(step.kind)) {
      if (id.sending !== 'nothing') return 'government_id';
    } else if (WAITS_FOR_THE_PERSON.includes(step.status)) {
      return step.kind;
    }
  }
  return undefined;
}

/** When the person last sent something the country asks for. */
export function lastSentAt(profile: ProviderKycProfile): Date | undefined {
  return profile.steps
    .filter((step) => step.required)
    .reduce<Date | undefined>(
      (last, { submittedAt: sent }) =>
        sent !== undefined && (last === undefined || sent > last) ? sent : last,
      undefined,
    );
}

/** Whether everything is there and the server does not know yet that it is all
 * (`submit_kyc_for_review`): that call got lost, or the page used to leave it to a button.
 *
 * Never for somebody verified. The server works their standing out again on every such call. */
export function needsHandOver(profile: ProviderKycProfile, pack: CountryPack | undefined): boolean {
  if (profile.overallStatus === 'verified') return false;
  const sent = lastSentAt(profile);
  if (sent === undefined || nextToSend(profile, pack) !== undefined) return false;
  const told = profile.submittedForReviewAt;
  return told === undefined || sent > told;
}
