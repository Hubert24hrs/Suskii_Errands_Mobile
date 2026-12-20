// Ask Suskii v3's help search: the verified facts in knowledge.ts, ranked by plain word overlap
// (BM25). No model and no network: the same question always finds the same facts, and a fact the
// search did not return is one the reply cannot cite. The pages are the only ones `open_page` may
// name; the app keeps its own copy of the list and ignores any other key.

import { type Fact, FACTS, PAGES } from "./knowledge.ts";

export const PAGE_KEYS: ReadonlySet<string> = new Set(PAGES.map((p) => p.key));

const STOP = new Set(
  ("a an and are as at be but by can do does for from how i if in is it its me my of on or so that the " +
    "their then there this to was what when where which who why will with you your i'm im").split(" "),
);
// The words people use for the words the facts use.
const SYNONYMS: Record<string, string[]> = {
  money: ["pay", "payment", "wallet", "withdraw"],
  cashout: ["withdraw", "withdrawal"],
  withdraw: ["withdrawal", "payout"],
  subscribe: ["subscription", "premium", "gold", "vip"],
  subscription: ["premium", "gold", "vip", "plan"],
  plan: ["premium", "gold", "vip", "subscription"],
  dating: ["meet"],
  match: ["meet", "like"],
  swipe: ["like", "pass", "stack", "discover"],
  date: ["meet"],
  event: ["events", "meetup"],
  events: ["event", "meetup"],
  delete: ["deletion", "close"],
  driver: ["provider"],
  rider: ["provider"],
  worker: ["provider"],
  errand: ["request", "errands"],
  order: ["request"],
  refund: ["refunds", "cancel", "dispute"],
  complain: ["support", "dispute", "report"],
  complaint: ["support", "dispute", "report"],
  scam: ["safety", "report", "off"],
  danger: ["sos", "emergency"],
  emergency: ["sos"],
  verify: ["verification", "kyc", "identity"],
  fee: ["charge", "commission", "service"],
  charge: ["fee", "service"],
  chargeback: ["bank", "reverse", "reversed"],
  ring: ["alert", "beep"],
  ringing: ["alert", "beep"],
  sound: ["alert", "beep"],
  alarm: ["alert", "beep"],
  stuck: ["progress", "stalled"],
  stalled: ["progress"],
  tip: ["tipping"],
};

function words(text: string): string[] {
  return text.toLowerCase().normalize("NFKD")
    // "Cash out" is one idea; left as two words, "out" matches every "sign out".
    .replace(/\bcash(?:ing|ed)?[\s-]+out\b/g, "cashout")
    .replace(/[^\p{L}\p{N}\s]/gu, " ").split(/\s+/)
    .filter((w) => w.length > 1 && !STOP.has(w))
    .map((w) => (w.length > 4 && w.endsWith("s") && !w.endsWith("ss") ? w.slice(0, -1) : w));
}

interface Indexed {
  fact: Fact;
  terms: Map<string, number>;
  length: number;
}

const INDEX: Indexed[] = FACTS.map((fact) => {
  const terms = new Map<string, number>();
  for (const w of words(`${fact.s} ${fact.t.replace(/_/g, " ")}`)) terms.set(w, (terms.get(w) ?? 0) + 1);
  return { fact, terms, length: [...terms.values()].reduce((a, b) => a + b, 0) };
});
const AVG = INDEX.reduce((a, d) => a + d.length, 0) / INDEX.length;
const DF = new Map<string, number>();
for (const d of INDEX) for (const t of d.terms.keys()) DF.set(t, (DF.get(t) ?? 0) + 1);

export interface HelpHit {
  statement: string;
  for_whom: string;
  /** The value is a setting the platform can change: say it is the current one. */
  may_change: boolean;
}

const AREAS = new Set(["account", "errands", "provider", "meet", "meet_plans", "safety"]);

export function searchHelp(query: string, area?: string, limit = 6): HelpHit[] {
  const base = words(query);
  const terms = new Set(base);
  for (const w of base) for (const s of SYNONYMS[w] ?? []) terms.add(s);
  if (!terms.size) return [];
  const k1 = 1.2, b = 0.75, n = INDEX.length;
  const scored: Array<{ d: Indexed; score: number }> = [];
  for (const d of INDEX) {
    if (area && AREAS.has(area) && d.fact.a !== area) continue;
    let score = 0;
    for (const t of terms) {
      const tf = d.terms.get(t);
      if (!tf) continue;
      const df = DF.get(t) ?? 0;
      const idf = Math.log(1 + (n - df + 0.5) / (df + 0.5));
      // A synonym counts for less than the word the person actually wrote.
      const weight = base.includes(t) ? 1 : 0.5;
      score += weight * idf * (tf * (k1 + 1)) / (tf + k1 * (1 - b + b * d.length / AVG));
    }
    if (score > 0) scored.push({ d, score });
  }
  scored.sort((x, y) => y.score - x.score);
  return scored.slice(0, limit).map(({ d }) => ({
    statement: d.fact.s,
    for_whom: d.fact.w,
    may_change: d.fact.l,
  }));
}

/** The page list as the prompt shows it: one line each. */
export function pageList(): string {
  return PAGES.map((p) => `  - ${p.key}: ${p.title}. ${p.about}`).join("\n");
}
