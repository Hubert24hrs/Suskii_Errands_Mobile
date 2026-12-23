import Link from 'next/link';
import { getDictionary, isLocale, type Locale } from '@/lib/i18n';
import type { FeatureSwitch } from '@/lib/featureSwitches';
import { WhenSwitchedOn } from '@/components/FeatureSwitch';
import { ProviderVerifyReminder } from '@/components/ProviderVerifyReminder';
import { HomeServicePicker } from './HomeServicePicker';
import { ProviderModeCard } from './ProviderModeCard';

type Props = { params: Promise<{ locale: string }> };

const cardHrefs = [
  '/requests/new',
  '/concierge',
  '/meet',
  '/wallet',
  '/referrals',
  '/requests',
  '/promos',
  '/support',
  '/settings',
] as const;

// Cards for pages behind a server switch: listed only while the switch is on. The Promos page
// is `mockOnly` (promos/page.tsx), so on a real backend its card stays off with it.
const switched: Partial<
  Record<(typeof cardHrefs)[number], { feature: FeatureSwitch; mockOnly?: boolean }>
> = {
  '/concierge': { feature: 'concierge.text' },
  '/referrals': { feature: 'referrals' },
  '/promos': { feature: 'promos', mockOnly: true },
};

export default async function DashboardPage({ params }: Props) {
  const { locale } = await params;
  if (!isLocale(locale)) return null;
  const dict = await getDictionary(locale as Locale);

  return (
    <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.dashboard.greeting}
      </h1>
      <p className="mt-md text-body-large text-ink-secondary dark:text-ink-dark-secondary">
        {dict.dashboard.subtitle}
      </p>
      <ProviderVerifyReminder locale={locale as Locale} dict={dict} />
      <HomeServicePicker locale={locale as Locale} dict={dict} />
      <div className="mt-xxl grid gap-xl sm:grid-cols-2">
        {dict.dashboard.cards.slice(0, cardHrefs.length).map((card, i) => {
          const gate = switched[cardHrefs[i]];
          const link = (
            <Link
              key={card.title}
              href={`/${locale}${cardHrefs[i]}`}
              className="rounded-lg border border-outline bg-surface-raised p-xl transition-colors duration-normal ease-standard hover:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:hover:border-brand-secondary"
            >
              <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
                {card.title}
              </h2>
              <p className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {card.body}
              </p>
            </Link>
          );
          return gate ? (
            <WhenSwitchedOn key={card.title} feature={gate.feature} mockOnly={gate.mockOnly}>
              {link}
            </WhenSwitchedOn>
          ) : (
            link
          );
        })}
        <ProviderModeCard locale={locale as Locale} dict={dict} />
      </div>
    </div>
  );
}
