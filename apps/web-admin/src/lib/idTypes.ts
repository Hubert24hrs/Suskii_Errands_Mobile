// The label for a kind of ID document as an officer reads it. Pure and import-free, so
// `node --test` loads it. Mirrors idTypeLabel in apps/mobile/lib/app/labels.dart.
//
// Kinds compare the way the server compares them (private.canonical_id_type): case and anything
// but letters are ignored, so `voters_card` and `votersCard` are one kind. Most rows on file carry
// the pack's own name, but a number registered under two spellings keeps the older one. A kind
// with no label still reads as words, never as a raw key.

const ALIASES: Readonly<Record<string, string>> = {
  driverslicense: 'driverslicence',
  intlpassport: 'passport',
  internationalpassport: 'passport',
};

function comparable(kind: string): string {
  const letters = kind.toLowerCase().replace(/[^a-z]/g, '');
  return ALIASES[letters] ?? letters;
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

export function idTypeLabel(labels: Readonly<Record<string, string>>, kind: string): string {
  const wanted = comparable(kind);
  const key = Object.keys(labels).find((candidate) => comparable(candidate) === wanted);
  return key === undefined ? humaniseIdType(kind) : labels[key];
}

/** The kinds another country than the person's own may have issued, so the form asks which one it was
 * (`submit_identity`). For any other kind the country of the account is the right one. */
export function namesItsCountry(kind: string): boolean {
  return ['passport', 'driverslicence'].includes(comparable(kind));
}
