// The kinds of ID: which ones a form offers, what it says about each, and how far a number can be
// judged without the server. Mirrors packages/suskii_domain/lib/src/entities/id_type.dart and
// catalog.dart, and the words of apps/mobile/lib/app/id_labels.dart.

import type { Dictionary } from '@/lib/i18n/en';
import type { CountryPack, IdKeyboard, IdTypeDetails } from '@/mocks/types';

type Pack = CountryPack | null | undefined;

/** The kinds offered when the pack names none (an older server): Nigeria's three. */
export const FALLBACK_ID_TYPES: readonly string[] = ['nin', 'passport', 'drivers_licence'];

/** The kinds the site has words of its own for, as the packs write them. Any other kind is offered
 * only with the server's words (`idTypeDetails`). */
export const KNOWN_ID_TYPES: readonly string[] = [
  'nin',
  'bvn',
  'voters_card',
  'drivers_licence',
  'passport',
  'national_id',
  'ghana_card',
  'sa_id',
  'resident_id',
  'refugee_id',
];

/** The kinds that another country than the account's own may have issued. The form says which one it
 * was, and `submit_identity` looks at it for these two only. */
export const ID_TYPES_WITH_ISSUING_COUNTRY: readonly string[] = ['passport', 'drivers_licence'];

const ALIASES: Readonly<Record<string, string>> = {
  driverslicense: 'driverslicence',
  intlpassport: 'passport',
  internationalpassport: 'passport',
};

/** Only the letters of a kind count, as on the server (`private.canonical_id_type`): `voters_card`
 * and `votersCard` are one kind. */
const lettersOf = (kind: string): string => kind.toLowerCase().replace(/[^a-z]/g, '');

function comparable(kind: string): string {
  const letters = lettersOf(kind);
  return ALIASES[letters] ?? letters;
}

export function isKnownIdType(kind: string): boolean {
  return KNOWN_ID_TYPES.some((known) => lettersOf(known) === lettersOf(kind));
}

/** `alien_id` reads "Alien ID" and `residencePermit` "Residence permit". */
export function humaniseIdType(kind: string): string {
  const words = kind
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .split(/[^A-Za-z0-9]+/)
    .filter((word) => word !== '')
    .map((word) => word.toLowerCase())
    .map((word) => (word === 'id' ? 'ID' : word));
  if (words.length === 0) return kind;
  words[0] = words[0].charAt(0).toUpperCase() + words[0].slice(1);
  return words.join(' ');
}

/** The label for a kind. One without a label still reads as words, never as a raw key. */
export function idTypeLabel(labels: Readonly<Record<string, string>>, kind: string): string {
  const wanted = comparable(kind);
  const key = Object.keys(labels).find((candidate) => comparable(candidate) === wanted);
  return key === undefined ? humaniseIdType(kind) : labels[key];
}

/** The kinds a form offers: the pack's own in the pack's order, or `FALLBACK_ID_TYPES` when it names
 * none. Without a pack nobody knows which country it is, and there are none. A kind that has no words
 * anywhere, neither the site's nor the server's, is left out, so the list can be empty. */
export function offeredIdTypes(pack: Pack): string[] {
  if (!pack) return [];
  const named = pack.acceptedIdTypes ?? [];
  const described = (kind: string) => {
    const said = pack.idTypeDetails?.[kind];
    return said?.label !== undefined && said.numberLabel !== undefined;
  };
  return [...new Set(named.length > 0 ? named : FALLBACK_ID_TYPES)].filter(
    (kind) => isKnownIdType(kind) || described(kind),
  );
}

/** Whether an ID of this kind is sent with a picture of it. */
export function idTypeNeedsPhoto(pack: Pack, kind: string): boolean {
  return pack?.idTypeDetails?.[kind]?.needsPhoto ?? true;
}

/** A text that says something. A blank one is no text. */
function text(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value.trim() : undefined;
}

/** Reads `id_type_details`, one entry for each kind. It comes with the answer every page starts on, so
 * nothing that stands in it may throw: what cannot be read is left out, and the site's own words stay. */
export function idTypeDetailsFromWire(value: unknown): Record<string, IdTypeDetails> {
  const details: Record<string, IdTypeDetails> = {};
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return details;
  for (const [kind, said] of Object.entries(value as Record<string, unknown>)) {
    if (said === null || typeof said !== 'object' || Array.isArray(said)) continue;
    const words = said as Record<string, unknown>;
    const keyboard = words['keyboard'];
    details[kind] = {
      label: text(words['label']),
      numberLabel: text(words['number_label']),
      numberHint: text(words['number_hint']),
      keyboard: keyboard === 'digits' || keyboard === 'text' ? keyboard : undefined,
      // Only this word takes the picture away.
      needsPhoto: words['photo'] !== 'none',
      photoHint: text(words['photo_hint']),
    };
  }
  return details;
}

const NOT_PART_OF_A_NUMBER =
  /[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0\u00A0\u1680\u2000-\u200A\u2010-\u2015\u202F\u205F\u2212\u3000\s./-]/g;

/** An ID number without what is no part of it, as the server drops it (`private.check_id_number`):
 * spaces and dashes of every kind, dots, slashes, and the characters that show nothing and come along
 * with a copied text. */
export function cleanIdNumber(typed: string): string {
  return typed.replace(NOT_PART_OF_A_NUMBER, '');
}

/** Nigeria's two numbers of eleven digits, the only ones whose length is certain. */
export function hasElevenDigits(pack: Pack, kind: string): boolean {
  return pack?.countryCode === 'NG' && (kind === 'nin' || kind === 'bvn');
}

/** Whether `number` can be one of this kind, as far as that is certain. Of any other kind only an
 * empty one is turned away here, and the server judges the rest (`private.identity_number_fits`). */
export function idNumberFits(pack: Pack, kind: string, number: string): boolean {
  const cleaned = cleanIdNumber(number);
  return hasElevenDigits(pack, kind) ? /^[0-9]{11}$/.test(cleaned) : cleaned !== '';
}

/** The words and the keyboard of the form for one kind of ID. */
export interface IdKindWords {
  label: string;
  numberLabel: string;
  numberHint: string;
  keyboard: IdKeyboard;
  /** What to photograph. */
  photoHint: string;
}

/** The server's words where it has any for this country, else the site's own. They are texts: a page
 * shows them as they are and never as HTML. */
export function idKindWords(dict: Dictionary, kind: string, pack: Pack): IdKindWords {
  const t = dict.provider.kyc.id;
  const own = ((): Omit<IdKindWords, 'label'> => {
    switch (kind) {
      case 'nin':
        return {
          numberLabel: t.idNumberNin,
          numberHint: t.idNumberNinHint,
          keyboard: 'digits',
          photoHint: t.idPhotoNin,
        };
      case 'bvn':
        return {
          numberLabel: t.idNumberBvn,
          numberHint: t.idNumberBvnHint,
          keyboard: 'digits',
          photoHint: t.idPhotoOther,
        };
      case 'passport':
        return {
          numberLabel: t.idNumberPassport,
          numberHint: t.idNumberPassportHint,
          keyboard: 'text',
          photoHint: t.idPhotoPassport,
        };
      case 'drivers_licence':
        return {
          numberLabel: t.idNumberLicence,
          numberHint: t.idNumberLicenceHint,
          keyboard: 'text',
          photoHint: t.idPhotoLicence,
        };
      case 'national_id':
      case 'resident_id':
      case 'refugee_id':
      case 'ghana_card':
      case 'voters_card':
        return {
          numberLabel: t.idNumberOther,
          numberHint: t.idNumberCardHint,
          keyboard: 'text',
          photoHint: t.idPhotoCard,
        };
      default:
        return {
          numberLabel: t.idNumberOther,
          numberHint: t.idNumberOtherHint,
          keyboard: 'text',
          photoHint: t.idPhotoOther,
        };
    }
  })();
  const said = pack?.idTypeDetails?.[kind];
  return {
    label: said?.label ?? idTypeLabel(dict.provider.kyc.idTypes, kind),
    numberLabel: said?.numberLabel ?? own.numberLabel,
    numberHint: said?.numberHint ?? own.numberHint,
    keyboard: said?.keyboard ?? own.keyboard,
    photoHint: said?.photoHint ?? own.photoHint,
  };
}
