import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { PolicyDocument } from '@/components/PolicyDocument';
import { childSafetyStandards } from '@/content/child-safety';

type Props = { params: Promise<{ locale: string }> };

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.legal.childSafetyTitle, description: dict.legal.childSafetyDescription };
}

/**
 * The CSAE standards page Google Play's Child Safety Standards declaration links to
 * (src/content/child-safety.ts; Meet v5 design §8.11). English for every locale.
 */
export default async function ChildSafetyPage({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <PolicyDocument
      title={dict.legal.childSafetyTitle}
      updated={childSafetyStandards.updated}
      sections={childSafetyStandards.sections}
    />
  );
}
