// The ID form without its page: what it asks for, what can be said about the answers without the
// server, what goes to the server, and where a refusal belongs. Mirrors
// apps/mobile/lib/features/provider/provider_id_form.dart.

import type { Dictionary } from '@/lib/i18n/en';
import { isAppError } from '@/mocks/errors';
import type { AppBootstrap, IdentityInput } from '@/mocks/types';
import {
  birthDateProblem,
  birthDateToWire,
  NO_BIRTH_DATE,
  type BirthDateParts,
} from './birthDate';
import { errorText } from './errorText';
import { featureOn } from './featureSwitches';
import type { IdState } from './idState';
import {
  cleanIdNumber,
  hasElevenDigits,
  ID_TYPES_WITH_ISSUING_COUNTRY,
  idNumberFits,
  idTypeNeedsPhoto,
  offeredIdTypes,
} from './idTypes';
import { bucketAccepts, redrawnDocument } from './imageUpload';

/**
 * The answers of the form, in its order and by the server's names for them. `submit_identity` refuses
 * a form with ERR_INVALID_ARGUMENT and puts the name into the DETAIL, which arrives as
 * `AppError.details`.
 */
export const IDENTITY_FIELDS = [
  'id_type',
  'issuing_country',
  'id_number',
  'first_name',
  'last_name',
  'date_of_birth',
  'photo_path',
] as const;
export type IdentityField = (typeof IDENTITY_FIELDS)[number];

/** What is wrong, at the answer it belongs to. */
export type IdProblems = Partial<Record<IdentityField, string>>;

/** The answer `error` turns away, or undefined when the refusal is about something else or does not
 * say. */
export function identityFieldOf(error: unknown): IdentityField | undefined {
  if (!isAppError(error, 'ERR_INVALID_ARGUMENT')) return undefined;
  return IDENTITY_FIELDS.find((field) => field === error.details);
}

/** What the person has filled in so far. The picture is kept beside it. */
export interface IdAnswers {
  kind?: string;
  /** The country chosen by hand, else the account's own. */
  country?: string;
  number: string;
  firstName: string;
  lastName: string;
  birthDate: BirthDateParts;
}

/** An empty form for this ID. It starts with the kind on file where there is one. */
export const emptyAnswers = (id: IdState): IdAnswers => ({
  kind: id.idType,
  number: '',
  firstName: '',
  lastName: '',
  birthDate: NO_BIRTH_DATE,
});

/** "Use another ID": the whole form from the start. */
export const ANOTHER_ID: IdState = {
  stage: 'notStarted',
  sending: 'numberAndPhoto',
  kindRule: 'ask',
  anotherIdAllowed: false,
  newNumberNeedsStaff: false,
};

/** What the server asked for although the form did not show it. */
export interface IdWanted {
  photo: boolean;
  details: boolean;
}

/** What the form asks for now. */
export interface IdQuestions {
  /** The kind it is about: the one on file, or the one chosen while the country still offers it. */
  kind?: string;
  number: boolean;
  /** First name, surname and birth date. */
  details: boolean;
  photo: boolean;
  /** The country a passport or a licence was issued by, as the form shows it. The other kinds have
   * none to show. */
  country?: string;
}

export function idQuestions(
  id: IdState,
  answers: IdAnswers,
  wanted: IdWanted,
  start: AppBootstrap | undefined,
): IdQuestions {
  const pack = start?.countryPack;
  const number = id.sending !== 'photoOnly';
  const chosen = answers.kind;
  const offered = chosen !== undefined && offeredIdTypes(pack).includes(chosen);
  const kind = id.kindRule === 'fixed' ? id.idType : offered ? chosen : undefined;
  return {
    kind,
    number,
    details: number && (wanted.details || featureOn(start, 'kyc.id_details')),
    photo:
      wanted.photo ||
      id.sending === 'photoOnly' ||
      (id.sending === 'numberAndPhoto' && (kind === undefined || idTypeNeedsPhoto(pack, kind))),
    country:
      number && kind !== undefined && ID_TYPES_WITH_ISSUING_COUNTRY.includes(kind)
        ? answers.country || start?.user?.countryCode || pack?.countryCode
        : undefined,
  };
}

/**
 * A file somebody chose, as it goes up, or what is wrong with it. A photo is redrawn first, so that the
 * place it was taken at and the rest of a camera's notes stay here. One that cannot be redrawn does not
 * go at all.
 */
export async function kycFile(dict: Dictionary, chosen: File): Promise<{ file: File } | { problem: string }> {
  const file = await redrawnDocument(chosen);
  if (file !== null && bucketAccepts('kyc-docs', file)) return { file };
  return {
    // The right kind of file, only damaged: "Use a JPEG" would send them round in a circle.
    problem: bucketAccepts('kyc-docs', chosen) ? dict.disputes.photoNotPrepared : dict.provider.kyc.fileType,
  };
}

/** What can be said without the server: something is empty, a NIN has too few digits, or there is no
 * such date. It judges the rest. */
export function missingAnswers(
  dict: Dictionary,
  asked: IdQuestions,
  answers: IdAnswers,
  hasPicture: boolean,
  start: AppBootstrap | undefined,
): IdProblems {
  const t = dict.provider.kyc.id;
  const pack = start?.countryPack;
  const problems: IdProblems = {};
  if (asked.number) {
    if (asked.kind === undefined) problems.id_type = t.idKindHint;
    if (cleanIdNumber(answers.number) === '') {
      problems.id_number = t.idNumberEmpty;
    } else if (asked.kind !== undefined && !idNumberFits(pack, asked.kind, answers.number)) {
      problems.id_number = elevenDigits(dict, asked.kind);
    }
  }
  if (asked.details) {
    if (answers.firstName.trim() === '') problems.first_name = t.idNameRefused;
    if (answers.lastName.trim() === '') problems.last_name = t.idNameRefused;
    const born = birthDateWords(dict, answers.birthDate);
    if (born !== undefined) problems.date_of_birth = born;
  }
  if (asked.photo && !hasPicture) problems.photo_path = t.idPhotoNeeded;
  return problems;
}

/** "A NIN has exactly 11 digits." */
export function elevenDigits(dict: Dictionary, kind: string): string {
  const t = dict.provider.kyc.id;
  return t.idNumberElevenDigits.replace('{kind}', kind === 'bvn' ? t.idNumberBvn : t.idNumberNin);
}

function birthDateWords(dict: Dictionary, parts: BirthDateParts): string | undefined {
  const t = dict.provider.kyc.id;
  switch (birthDateProblem(parts)) {
    case 'empty':
      return t.idBirthDateEmpty;
    case 'yearShort':
      return t.idBirthYearShort;
    case 'impossible':
      return t.idBirthDateImpossible;
    case undefined:
      return undefined;
  }
}

/** The form for `submit_identity`, with the picture at `photoPath`. Only for a form without anything
 * missing. */
export function identityInput(asked: IdQuestions, answers: IdAnswers, photoPath?: string): IdentityInput {
  return {
    idType: asked.kind ?? '',
    idNumber: cleanIdNumber(answers.number),
    photoPath,
    issuingCountry: asked.country,
    ...(asked.details
      ? {
          firstName: answers.firstName.trim(),
          lastName: answers.lastName.trim(),
          dateOfBirth: birthDateToWire(answers.birthDate),
        }
      : {}),
  };
}

/** What a form does with a refusal. */
export interface RefusedForm {
  /** At the answers it belongs to. */
  problems: IdProblems;
  /** Above the button, where it belongs to no answer. */
  failure?: string;
  /** What the form has to ask for from now on. */
  wanted: IdWanted;
  /** The picture itself was turned away, so another one is needed. */
  dropPicture: boolean;
  /** The server does not have the file, so the same picture goes up again. */
  uploadAgain: boolean;
}

/** Puts what `error` says where it belongs: at the answer the server names, else above the button.
 * `uploaded` is false while the picture had not arrived yet. */
export function refusedForm(
  dict: Dictionary,
  error: unknown,
  form: {
    asked: IdQuestions;
    answers: IdAnswers;
    wanted: IdWanted;
    hasPicture: boolean;
    uploaded: boolean;
  },
): RefusedForm {
  const t = dict.provider.kyc.id;
  const { asked, answers, uploaded } = form;
  const refusal: RefusedForm = {
    problems: {},
    wanted: { ...form.wanted },
    dropPicture: false,
    uploadAgain: false,
  };
  let field = identityFieldOf(error);
  if (isAppError(error, 'ERR_UPLOAD_NOT_FOUND')) {
    refusal.uploadAgain = true;
  } else if (isAppError(error, 'ERR_INVALID_ARGUMENT') && field === undefined) {
    // The picture itself was turned away, where nothing else was sent.
    if (!uploaded || !asked.number) field = 'photo_path';
    refusal.uploadAgain = true;
  }
  switch (field) {
    case undefined:
      // Everybody may put a picture into their own folder, so when storage says no to one it is the
      // day's limit.
      refusal.failure =
        isAppError(error, 'ERR_RATE_LIMITED') || (!uploaded && isAppError(error, 'ERR_PERMISSION_DENIED'))
          ? t.idTooOften
          : errorText(dict, error);
      break;
    case 'id_type':
      refusal.problems.id_type = t.idKindRefused;
      break;
    case 'issuing_country':
      // Asked for a kind of ID this page shows no country for.
      if (asked.country === undefined) refusal.failure = t.idCountryRefused;
      else refusal.problems.issuing_country = t.idCountryRefused;
      break;
    case 'id_number':
      refusal.problems.id_number = t.errIdNumberRefused;
      break;
    case 'first_name':
    case 'last_name':
      refusal.wanted.details = true;
      refusal.problems[field] = t.idNameRefused;
      break;
    case 'date_of_birth':
      refusal.wanted.details = true;
      refusal.problems.date_of_birth = birthDateWords(dict, answers.birthDate) ?? t.idBirthDateRefused;
      break;
    case 'photo_path':
      // Without a picture from here it is the one on file that is no good.
      refusal.problems.photo_path = form.hasPicture ? t.idPhotoRefused : t.idPhotoNeeded;
      refusal.wanted.photo = true;
      refusal.dropPicture = true;
      break;
  }
  return refusal;
}
