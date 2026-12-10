import { exponentOf } from '@/lib/money';

// Symbols for the console's compact display. The exponent comes from the one table in
// @/lib/money: a local copy here missed XOF, so a CFA amount would have shown a hundredth of its
// value (the RWF bug on the customer site, 2026-12-01). An unknown code still renders, at 2.
const SYMBOLS: Record<string, string> = {
  NGN: '₦',
  KES: 'KSh',
  GHS: 'GH₵',
  ZAR: 'R',
  UGX: 'USh',
  RWF: 'RWF ',
  XOF: 'CFA ',
  USD: '$',
};

function textExponent(currency: string): number {
  try {
    return exponentOf(currency);
  } catch {
    return 2;
  }
}

export function formatMoney(amountMinor: number, currency: string): string {
  const meta = { exponent: textExponent(currency), symbol: SYMBOLS[currency] ?? `${currency} ` };
  const major = amountMinor / 10 ** meta.exponent;
  const formatted = major.toLocaleString('en-NG', {
    minimumFractionDigits: meta.exponent,
    maximumFractionDigits: meta.exponent,
  });
  return `${meta.symbol}${formatted}`;
}

export function MoneyText({
  amountMinor,
  currency,
  className,
}: {
  amountMinor: number;
  currency: string;
  className?: string;
}) {
  return <span className={className}>{formatMoney(amountMinor, currency)}</span>;
}
