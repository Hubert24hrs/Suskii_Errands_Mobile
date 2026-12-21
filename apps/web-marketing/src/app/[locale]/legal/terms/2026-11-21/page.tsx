import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { PolicyDocument } from '@/components/PolicyDocument';
import type { PolicySection } from '@/content/privacy-policy';
import { TERMS_EFFECTIVE_DATE } from '@/content/terms-of-service';
import { termsOfService20261121 } from '@/content/terms-of-service-2026-11-21';

type Props = { params: Promise<{ locale: string }> };

const pageTitle = (title: string) => `${title} of 21 November 2026`;

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  // Readable by anyone with the link, but a search should find the version in force.
  return { title: pageTitle(dict.legal.termsTitle), robots: { index: false } };
}

const aboutThisVersion: PolicySection = {
  heading: 'About this version',
  blocks: [
    {
      kind: 'p',
      text: `These are our terms of service of 21 November 2026. They still apply to an account created before our terms of ${TERMS_EFFECTIVE_DATE} took effect, as those terms explain, until the account stops working. Our current terms are at suskiierrand.com/en/legal/terms.`,
    },
  ],
};

/**
 * The terms of 21 November 2026 (src/content/terms-of-service-2026-11-21.ts), kept readable
 * after version 2 took over /legal/terms; the version 1 legal_documents rows point here.
 * English for every locale.
 */
export default async function TermsOf21November2026Page({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <PolicyDocument
      title={pageTitle(dict.legal.termsTitle)}
      updated={termsOfService20261121.updated}
      sections={[aboutThisVersion, ...termsOfService20261121.sections]}
    />
  );
}
