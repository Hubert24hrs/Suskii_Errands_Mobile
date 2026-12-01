import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { PolicyDocument } from '@/components/PolicyDocument';
import { meetGuidelines } from '@/content/meet-guidelines';

type Props = { params: Promise<{ locale: string }> };

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.legal.meetGuidelinesTitle };
}

/**
 * The Suskii Meet guidelines a person accepts before using Meet (src/content/meet-guidelines.ts);
 * the `meet_guidelines` legal_documents rows point here. English for every locale.
 */
export default async function MeetGuidelinesPage({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <PolicyDocument
      title={dict.legal.meetGuidelinesTitle}
      updated={meetGuidelines.updated}
      sections={meetGuidelines.sections}
    />
  );
}
