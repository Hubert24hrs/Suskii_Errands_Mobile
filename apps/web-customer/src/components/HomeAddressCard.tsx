'use client';

// The home address in settings (2026-12-01), the default pickup, with the way
// to set or change it. Mirrors the app profile's "Home address" row.

import Link from 'next/link';
import { useParams } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { placesRepository } from '@/lib/repositories';

export function HomeAddressCard({ dict }: { dict: Dictionary }) {
  const { locale } = useParams<{ locale: string }>();
  const home = useQuery({ queryKey: ['homePlace'], queryFn: () => placesRepository.getHomePlace() });
  return (
    <section
      data-testid="settings-home-address"
      className="flex flex-wrap items-center justify-between gap-md rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <div className="flex min-w-0 flex-col gap-xs">
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{dict.address.homeAddress}</h2>
        <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {home.data?.label ?? dict.address.notSet}
        </p>
      </div>
      <Link href={`/${locale}/address`} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {dict.address.change}
      </Link>
    </section>
  );
}
