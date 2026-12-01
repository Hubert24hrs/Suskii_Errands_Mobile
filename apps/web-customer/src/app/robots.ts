import type { MetadataRoute } from 'next';

// The customer app is a signed-in product, not a site to index, and Suskii
// Meet must never be crawled (design §7.1). The marketing site is indexed.
export default function robots(): MetadataRoute.Robots {
  return { rules: { userAgent: '*', disallow: '/' } };
}
