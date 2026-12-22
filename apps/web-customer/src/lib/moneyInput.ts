// The text of a money box (components/MoneyField.tsx) and the amount it stands for: digits and one
// point, as the app's box takes them, turned into integer minor units with string math only.
// `exponent` is the currency's number of decimals (@/lib/money). Import-free, so `node --test`
// can load it.

/**
 * What the box keeps of what somebody typed or pasted. A grouping comma, a currency sign or a
 * decimal too many is left out, so the box always shows exactly the amount it reports.
 */
export function amountText(raw: string, exponent: number): string {
  const [whole, ...rest] = raw.replace(/[^\d.]/g, '').split('.');
  // Twelve digits of units stay an exact integer in minor units, whatever the currency.
  const units = whole.slice(0, 12);
  if (rest.length === 0) return units;
  const decimals = rest.join('');
  // A currency without decimals still takes ".00": losing its point would turn 1500.00 into 150000.
  return `${units}.${exponent === 0 ? decimals.replace(/[^0]/g, '').slice(0, 2) : decimals.slice(0, exponent)}`;
}

/** The minor units a box's text stands for, or null while it holds no digit. */
export function amountToMinor(text: string, exponent: number): number | null {
  if (!/\d/.test(text)) return null;
  const [whole, decimals = ''] = text.split('.');
  return Number.parseInt(`0${whole}${decimals.slice(0, exponent).padEnd(exponent, '0')}`, 10);
}

/** An amount that came from somewhere else than the keyboard, as text for the box. */
export function minorToAmountText(minor: number, exponent: number): string {
  if (exponent === 0) return String(minor);
  const digits = String(minor).padStart(exponent + 1, '0');
  return `${digits.slice(0, -exponent)}.${digits.slice(-exponent)}`;
}
