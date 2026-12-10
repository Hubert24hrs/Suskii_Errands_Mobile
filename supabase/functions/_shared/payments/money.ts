// Minor units are ours; major units are the gateway's. Flutterwave takes and reports amounts as
// JSON numbers in major units (`"amount": 1000`, `"app_fee": 14`, `"fee": 10.75`), so every value
// crosses this boundary exactly once, here.
//
// ISO 4217 exponents for the currencies a country pack can name. A currency missing from the table
// is refused rather than guessed: sending a Rwandan franc amount scaled by 100 would charge a
// customer a hundred times the price.

const EXPONENTS: Readonly<Record<string, number>> = {
  NGN: 2,
  RWF: 0,
  KES: 2,
  GHS: 2,
  ZAR: 2,
  UGX: 0,
  XOF: 0,
  USD: 2,
};

export function exponentOf(currency: string): number {
  const exponent = EXPONENTS[currency.toUpperCase()];
  if (exponent === undefined) throw new Error(`unsupported currency ${currency}`);
  return exponent;
}

/** 1250050 NGN minor → 12500.5; 5000 RWF minor → 5000. */
export function toMajor(minor: number, currency: string): number {
  if (!Number.isSafeInteger(minor)) throw new Error("minor units must be a safe integer");
  const exponent = exponentOf(currency);
  return exponent === 0 ? minor : Number((minor / 10 ** exponent).toFixed(exponent));
}

/**
 * A gateway's major-unit number back to minor units. Parsed from its decimal text rather than
 * multiplied, so 1000.1 becomes 100010 and not 100009.99…; anything finer than the currency's
 * exponent is rounded half-up, which only a malformed response would need.
 */
export function fromMajor(major: unknown, currency: string): number | undefined {
  const value = typeof major === "string" ? Number(major) : major;
  if (typeof value !== "number" || !Number.isFinite(value)) return undefined;
  const exponent = exponentOf(currency);
  const [whole, fraction = ""] = Math.abs(value).toFixed(Math.min(exponent + 2, 20)).split(".");
  const kept = fraction.slice(0, exponent).padEnd(exponent, "0");
  const roundUp = fraction.length > exponent && Number(fraction[exponent]) >= 5;
  const minor = Number(whole + kept) + (roundUp ? 1 : 0);
  return value < 0 ? -minor : minor;
}
