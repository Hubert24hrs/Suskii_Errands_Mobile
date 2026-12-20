import Link from 'next/link';
import type { Metadata } from 'next';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import { FeatureGrid } from '@/components/FeatureGrid';
import { Container } from '@/components/Container';
import { StoreBadges } from '@/components/StoreBadges';

type Props = { params: Promise<{ locale: string }> };

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const dict = await getDictionary(locale);
  return { title: dict.meet.title, description: dict.meet.subtitle };
}

export default async function MeetPage({ params }: Props) {
  const { locale } = await params;
  const dict = await getDictionary(locale as Locale);

  return (
    <>
      <Container className="py-xxxl">
        <h1 className="text-display-small text-ink-primary dark:text-ink-dark-primary">
          {dict.meet.title}
        </h1>
        <p className="mt-md max-w-2xl text-body-large text-ink-secondary dark:text-ink-dark-secondary">
          {dict.meet.subtitle}
        </p>
      </Container>
      <FeatureGrid items={dict.meet.features} columns={2} />
      <Container className="flex flex-col items-center gap-xl pb-xxxl text-center">
        <Link
          href={`/${locale}/legal/meet-guidelines`}
          className="text-body-large font-semibold text-brand-primary hover:text-brand-primary-strong dark:text-brand-secondary"
        >
          {dict.meet.guidelinesCta}
        </Link>
        <StoreBadges googlePlayLabel={dict.common.googlePlay} downloadLabel={dict.meet.cta} />
      </Container>
    </>
  );
}
