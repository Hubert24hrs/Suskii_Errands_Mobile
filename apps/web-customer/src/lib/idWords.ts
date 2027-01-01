// What a person reads about their ID. How far it has come and what is still to be sent is said by
// `IdState`; here it only gets words. Mirrors apps/mobile/lib/app/id_labels.dart.

import type { Dictionary } from '@/lib/i18n/en';
import type { IdStage, IdState } from './idState';

/** Pending, Verified or Rejected (owner, 2026-12-30), and before them what is missing. */
export function idStageLabel(dict: Dictionary, stage: IdStage): string {
  const { id, overall } = dict.provider.kyc;
  switch (stage) {
    case 'notStarted':
      return overall.not_started;
    case 'photoMissing':
      return id.idPhotoMissing;
    case 'numberMissing':
      return id.idNumberMissing;
    case 'waiting':
      return overall.in_review;
    case 'numberRefused':
    case 'photoRefused':
    case 'bothRefused':
      return overall.rejected;
    case 'verified':
      return overall.verified;
    case 'expired':
      return overall.expired;
  }
}

export function idStageTone(stage: IdStage): 'neutral' | 'info' | 'success' | 'warning' | 'error' {
  switch (stage) {
    case 'notStarted':
      return 'neutral';
    case 'photoMissing':
    case 'numberMissing':
      return 'warning';
    case 'waiting':
      return 'info';
    case 'verified':
      return 'success';
    default:
      return 'error';
  }
}

/** One sentence to the stage: what is missing, what happens next, or why something was refused. */
export function idStageBody(dict: Dictionary, state: IdState): string {
  const { id, idWaiting } = dict.provider.kyc;
  switch (state.stage) {
    case 'notStarted':
      return id.idNotStartedBody;
    case 'photoMissing':
      return id.idPhotoMissingBody;
    case 'numberMissing':
      return id.idNumberMissingBody;
    case 'waiting':
      return idWaiting;
    case 'numberRefused':
    case 'photoRefused':
    case 'bothRefused':
      return idRefusal(dict, state);
    case 'verified':
      return id.idVerifiedBody;
    case 'expired':
      return id.idExpiredBody;
  }
}

/** Why staff refused it. Two halves refused for two reasons get both, each on a line of its own. */
export function idRefusal(dict: Dictionary, state: IdState): string {
  const { id, refused } = dict.provider.kyc;
  const reason = (key: string | undefined): string => {
    switch (key) {
      case 'kycRejectDocUnreadable':
      case 'kycRejectDocExpired':
      case 'kycRejectMismatch':
        return refused[key];
      default:
        // The word for any other speaks of a step, and nobody was shown one here.
        return id.idNotApproved;
    }
  };
  const reasons = [
    ...(state.stage === 'photoRefused' ? [] : [reason(state.numberReasonKey)]),
    ...(state.stage === 'numberRefused' ? [] : [reason(state.photoReasonKey)]),
  ];
  return [...new Set(reasons)].join('\n');
}

/** The button that goes on from this stage, or undefined while nothing is left to send. */
export function idActionLabel(dict: Dictionary, stage: IdStage): string | undefined {
  const { id } = dict.provider.kyc;
  switch (stage) {
    case 'notStarted':
      return id.idActionStart;
    case 'photoMissing':
      return id.idActionPhoto;
    case 'numberMissing':
      return id.idActionNumber;
    case 'waiting':
    case 'verified':
      return undefined;
    default:
      return id.idActionAgain;
  }
}

/** What the form says above its fields: which half is wanted and which one stays, and why something
 * was refused. */
export function idFormIntro(dict: Dictionary, state: IdState): { keeps?: string; why?: string } {
  const { id } = dict.provider.kyc;
  switch (state.stage) {
    case 'notStarted':
    case 'waiting':
    case 'verified':
      return {};
    case 'photoMissing':
      return { keeps: id.idPhotoMissingBody };
    case 'numberMissing':
      return { keeps: id.idNumberMissingBody };
    case 'expired':
      return { why: id.idExpiredBody };
    default:
      return {
        keeps:
          state.sending === 'numberOnly'
            ? id.idOnlyNumberRefused
            : state.sending === 'photoOnly'
              ? id.idOnlyPhotoRefused
              : undefined,
        why: idRefusal(dict, state),
      };
  }
}
