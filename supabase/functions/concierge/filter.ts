// The output filter (ai-design §6.2): what leaves for the customer, whatever the model wrote.
//
// - Links: only to the app's own domain. A link is how a scam travels in an assistant's voice.
// - Phone numbers, accounts, cards and IDs: removed. The reply is redacted like the input.
// - Amounts: only ones a tool returned this turn. A number the model worked out itself is the
//   thing §1 rule 2 exists to stop, and is reported so the caller can ask again.
// - Dashes used as punctuation: rewritten (see `undash`).
//
// The errand fields the model fills in (`filterSlot`) get the first two: they reach the request
// card, the posted request and the providers who read it.

import { amountDigits } from "../_shared/ai/money.ts";
import { redact } from "../_shared/ai/redact.ts";

const URL = /\b(?:https?:\/\/|www\.)[^\s)]+/gi;
// A host written without a scheme: "pay-me.ng", "bit.ly/x", "wa.me/234...". Either a path follows
// it or its top-level domain is on this list, so "St.Mary", "Done.Tap", "photo.jpg", "2.5km" and
// "₦3,500.50" are words and numbers, not links. The list leaves out the ones that are everyday
// words ("me", "to", "us"): a sentence missing a space is likelier than a bare link to one of
// them, and with a path they are caught anyway. Nothing directly before it that a host could
// continue from: the host of an email address is the redaction's, and a link with a scheme has
// already been judged whole.
const TLDS = "com|net|org|info|biz|io|co|ly|ng|rw|ke|gh|za|ug|tz|ci|sn|cm|uk|ai|tv|cc|ws|gg|xyz|" +
  "online|site|link|top|shop|store|live|app|click|vip|icu|tk|ml|ga|cf|gq|africa";
const BARE_HOST = new RegExp(
  String.raw`(?<![@\w.\/-])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+` +
    String.raw`(?:(?:${TLDS})(?![a-z0-9-])(?:[/?#][^\s)]*)?|[a-z]{2,24}\/[^\s)]*)`,
  "gi",
);
const ALLOWED_HOST = /^(?:https?:\/\/)?(?:www\.|app\.)?suskiierrand\.com(?:[/?#]|$)/i;
const PLACEHOLDER = /<(?:EMAIL|CARD|PHONE|GOV_ID|ACCOUNT|NUMBER)_\d+>/g;
export const AMOUNT =
  /(?:₦|NGN|N(?=\d)|KSh|KES|GH₵|GHS|USh|UGX|RWF|FRw|XOF|F?CFA|ZAR|\bR(?=\s?\d))\s?\d[\d,]*(?:\.\d+)?|\d[\d,]*(?:\.\d+)?\s?(?:naira|shillings?|cedis?|rand|francs?)\b/gi;

export interface Filtered {
  reply: string;
  removedLinks: number;
  redacted: number;
  unknownAmounts: string[];
}

/** Links off the app removed, then numbers, accounts, cards and emails replaced by "[removed]". */
function scrub(input: string): { text: string; removedLinks: number; redacted: number } {
  let removedLinks = 0;
  const drop = (url: string) => {
    if (ALLOWED_HOST.test(url)) return url;
    removedLinks++;
    return "";
  };
  const r = redact(input.replace(URL, drop).replace(BARE_HOST, drop));
  return {
    text: r.text.replace(PLACEHOLDER, "[removed]"),
    removedLinks,
    redacted: Object.values(r.counts).reduce((a, b) => a + (b ?? 0), 0),
  };
}

/** A free-text errand field the model wrote, before it is validated, stored or shown. */
export function filterSlot(value: string): string {
  return scrub(value).text.replace(/\s{2,}/g, " ").trim();
}

export function filterReply(reply: string, allowedAmounts: string[]): Filtered {
  const { text, removedLinks, redacted } = scrub(reply);

  const allowed = new Set(allowedAmounts.map(amountDigits));
  const unknownAmounts = [...text.matchAll(AMOUNT)]
    .map((m) => m[0])
    .filter((a) => !allowed.has(amountDigits(a)));
  return {
    reply: undash(text.replace(/\s{2,}/g, " ").trim()),
    removedLinks,
    redacted,
    unknownAmounts,
  };
}

// A range, whichever dash the model used for it: "₦2,000 - ₦5,000", "2 – 3 hours", "9am–5pm",
// "Mon – Fri". The left side may carry a unit ("9am", "50%"); the right side starts with an
// amount, a number or another day or month. A spaced ASCII hyphen counts, an unspaced one ("2-3")
// is left alone. This runs before the clause rules, which would otherwise turn a price band into
// two separate prices ("₦2,000, ₦5,000").
const NAMES = "Mon|Tue|Wed|Thu|Fri|Sat|Sun|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec";
const DAY_OR_MONTH = String.raw`(?:${NAMES})\p{Ll}*\.?`;
const RANGE_DASH = new RegExp(
  String.raw`(\d[\p{L}%]*|\b${DAY_OR_MONTH})(?:\s*[–—]\s*|\s+-\s+)` +
    String.raw`(?=(?:₦|NGN|N|KSh|KES|GH₵|GHS|USh|UGX|RWF|FRw|XOF|F?CFA|ZAR|R)?\s?\d|${DAY_OR_MONTH}(?!\p{L}))`,
  "gu",
);

// Suskii's copy uses no dashes as punctuation (owner brief 2026-12-01). Version 2 of the prompt
// asks for that; this makes it true for both versions, so the public app's version 1 replies
// read the same way without changing a prompt those turns are recorded against. A range becomes
// "to", a dash between clauses a comma, and a hyphen inside a word ("e-mail") is left alone.
export function undash(text: string): string {
  return text
    .replace(RANGE_DASH, "$1 to ")
    .replace(/\s*[—–]+\s*/g, ", ")
    .replace(/(\S) - (?=\S)/g, "$1, ")
    .replace(/,\s*([,.!?;:])/g, "$1")
    .replace(/:,\s*/g, ": ")
    .replace(/^,\s*/, "")
    .replace(/,\s*$/, "")
    .trim();
}
