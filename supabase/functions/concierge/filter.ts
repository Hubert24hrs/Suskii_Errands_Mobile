// The output filter (ai-design §6.2): what leaves for the customer, whatever the model wrote.
//
// - Links: only to the app's own domain. A link is how a scam travels in an assistant's voice.
// - Phone numbers, accounts, cards and IDs: removed. The reply is redacted like the input.
// - Amounts: only ones a tool returned this turn. A number the model worked out itself is the
//   thing §1 rule 2 exists to stop, and is reported so the caller can ask again.
// - Dashes used as punctuation: rewritten (see `undash`).

import { amountDigits } from "../_shared/ai/money.ts";
import { redact } from "../_shared/ai/redact.ts";

const URL = /\b(?:https?:\/\/|www\.)[^\s)]+/gi;
const ALLOWED_HOST = /^(?:https?:\/\/)?(?:www\.|app\.)?suskiierrand\.com(?:[/?#]|$)/i;
export const AMOUNT =
  /(?:₦|NGN|N(?=\d)|KSh|KES|GH₵|GHS|USh|UGX|RWF|FRw|XOF|F?CFA|ZAR|\bR(?=\s?\d))\s?\d[\d,]*(?:\.\d+)?|\d[\d,]*(?:\.\d+)?\s?(?:naira|shillings?|cedis?|rand|francs?)\b/gi;

export interface Filtered {
  reply: string;
  removedLinks: number;
  redacted: number;
  unknownAmounts: string[];
}

export function filterReply(reply: string, allowedAmounts: string[]): Filtered {
  let removedLinks = 0;
  let text = reply.replace(URL, (url) => {
    if (ALLOWED_HOST.test(url)) return url;
    removedLinks++;
    return "";
  });
  const r = redact(text);
  text = r.text.replace(/<(?:EMAIL|CARD|PHONE|GOV_ID|ACCOUNT|NUMBER)_\d+>/g, "[removed]");
  const redacted = Object.values(r.counts).reduce((a, b) => a + (b ?? 0), 0);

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
