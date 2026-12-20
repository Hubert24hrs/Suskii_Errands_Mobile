import type { MetadataRoute } from 'next';
import { locales } from '@/lib/i18n';
import { cities } from '@/lib/cities';
import { SITE_ORIGIN } from '@/lib/site';

const staticRoutes = [
  '',
  '/how-it-works',
  '/services',
  '/become-a-provider',
  '/businesses',
  '/safety',
  '/referrals',
  '/faq',
  '/contact',
  '/legal/privacy',
  '/legal/terms',
  '/legal/meet-guidelines',
  '/legal/child-safety',
  '/delete-account',
];

export default function sitemap(): MetadataRoute.Sitemap {
  return locales.flatMap((locale) => [
    ...staticRoutes.map((route) => ({
      url: `${SITE_ORIGIN}/${locale}${route}`,
      lastModified: new Date(),
    })),
    ...cities.map((city) => ({
      url: `${SITE_ORIGIN}/${locale}/cities/${city}`,
      lastModified: new Date(),
    })),
  ]);
}
