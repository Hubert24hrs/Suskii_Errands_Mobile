import { Suspense } from 'react';
import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { FeatureGrid } from '@/components/FeatureGrid';
import { Container } from '@/components/Container';
import { ReferralInvite } from '@/components/ReferralInvite';
import { StoreBadges } from '@/components/StoreBadges';

type Props = { params: Promise<{ locale: string }> };

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.referrals.metaTitle, description: dict.referrals.subtitle };
}

// Where the app's invitation link lands (`referralShareLink` in packages/suskii_core). The
// page is static, so the code in the link is read in the browser. It says how to join, where to
// type the code and that no reward is paid (OD-85): with the server's `referrals` switch turned
// off, or a reward turned on, these words and the FAQ answer change too.
export default async function ReferralsPage({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <>
      <Container className="py-xxxl">
        <h1 className="text-display-small text-ink-primary dark:text-ink-dark-primary">
          {dict.referrals.title}
        </h1>
        <p className="mt-md max-w-2xl text-body-large text-ink-secondary dark:text-ink-dark-secondary">
          {dict.referrals.subtitle}
        </p>
        <p
          data-testid="referral-rewards-note"
          className="mt-md max-w-2xl text-body-large text-ink-secondary dark:text-ink-dark-secondary"
        >
          {dict.referrals.rewardsNote}
        </p>
        <Suspense fallback={null}>
          <ReferralInvite
            title={dict.referrals.invitedTitle}
            codeLabel={dict.referrals.codeLabel}
            body={dict.referrals.invitedBody}
          />
        </Suspense>
      </Container>
      <FeatureGrid items={dict.referrals.steps} />
      <Container className="pb-xxxl text-center">
        <StoreBadges
          googlePlayLabel={dict.common.googlePlay}
          downloadLabel={dict.referrals.cta}
        />
      </Container>
    </>
  );
}
