import { notFound } from 'next/navigation';
import type { Dictionary } from './en';

// English only for now. The [locale] route segment stays so another language
// can be added without moving routes; /pcm URLs redirect to /en in next.config.ts.
export const locales = ['en'] as const;
export type Locale = (typeof locales)[number];

const dictionaries: Record<Locale, () => Promise<{ default: Dictionary }>> = {
  en: () => import('./en'),
};

export function isLocale(value: string): value is Locale {
  return (locales as readonly string[]).includes(value);
}

// Pages render alongside the [locale] layout, so a page can ask for an unknown
// locale (say /xx) before the layout's own notFound() runs: answer 404 here too.
export async function getDictionary(locale: Locale): Promise<Dictionary> {
  if (!isLocale(locale)) notFound();
  return (await dictionaries[locale]()).default;
}
