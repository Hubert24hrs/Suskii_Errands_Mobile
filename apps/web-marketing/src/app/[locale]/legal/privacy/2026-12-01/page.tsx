import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { PolicyDocument } from '@/components/PolicyDocument';
import type { PolicySection } from '@/content/privacy-policy';
import { PRIVACY_EFFECTIVE_DATE } from '@/content/privacy-policy';
import { privacyPolicy20261201 } from '@/content/privacy-policy-2026-12-01';

type Props = { params: Promise<{ locale: string }> };

const pageTitle = (title: string) => `${title} of 1 December 2026`;

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  // Readable by anyone with the link, but a search should find the version in force.
  return { title: pageTitle(dict.legal.privacyTitle), robots: { index: false } };
}

const aboutThisVersion: PolicySection = {
  heading: 'About this version',
  blocks: [
    {
      kind: 'p',
      text: `This is our privacy policy of 1 December 2026. It still applies to an account created before our privacy policy of ${PRIVACY_EFFECTIVE_DATE} took effect, as that policy explains, until the account stops working. Our current privacy policy is at suskiierrand.com/en/legal/privacy.`,
    },
  ],
};

/**
 * The privacy policy of 1 December 2026 (src/content/privacy-policy-2026-12-01.ts), kept
 * readable after version 2 took over /legal/privacy; the version 1 legal_documents rows point
 * here. English for every locale.
 */
export default async function PrivacyOf1December2026Page({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <PolicyDocument
      title={pageTitle(dict.legal.privacyTitle)}
      updated={privacyPolicy20261201.updated}
      sections={[aboutThisVersion, ...privacyPolicy20261201.sections]}
    />
  );
}
