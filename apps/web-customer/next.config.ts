import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { NextConfig } from 'next';
import { securityHeaders } from '../../packages/web-config/securityHeaders';

const dirname = path.dirname(fileURLToPath(import.meta.url));

// The browserslist in the root package.json names the oldest browsers for the scripts. The tools
// that write the CSS read it too. They take the entry "css", which is their own default.
process.env.BROWSERSLIST_ENV = 'css';

const nextConfig: NextConfig = {
  // Monorepo: trace output files from the repo root, not the user's home dir
  // (Next otherwise picks up a stray package-lock.json above the workspace).
  outputFileTracingRoot: path.join(dirname, '../..'),
  poweredByHeader: false,
  // `next dev` would write an AGENTS.md into this folder, and a build started by a coding agent
  // would stop to offer an upgrade. The repository has its own rules and its own scanners.
  agentRules: false,
  // With version 16 a page of `next dev` reacts only at localhost. At 127.0.0.1, which is the same
  // computer, the page would come and nothing on it would work. Only `next dev` reads this.
  allowedDevOrigins: ['127.0.0.1'],
  experimental: {
    agentUpgrade: false,
    // New in version 16 and on by default: a page that was not loaded ahead shows before its title
    // is there. The title is then empty for a moment, and a screen reader hears the heading of the
    // page that is being left.
    optimisticRouting: false,
    // A link is loaded ahead in one answer that holds the page and what stands around it, as in
    // version 15. By itself version 16 asks for the two apart, and the texts of the site, which
    // both of them carry, come twice.
    prefetchInlining: { maxSize: Infinity, maxBundleSize: Infinity },
  },
  // How long a browser keeps a picture without asking again, in seconds: the minute of version 15.
  // Version 16 makes it four hours.
  images: { minimumCacheTTL: 60 },
  // Nigerian Pidgin (/pcm) was retired on 2026-12-01: the platform is English
  // only. Old links and bookmarks keep working, permanently moved to /en with
  // the rest of the path and the query string carried over.
  async redirects() {
    return [
      { source: '/pcm', destination: '/en', permanent: true },
      { source: '/pcm/:path*', destination: '/en/:path*', permanent: true },
    ];
  },
  async headers() {
    return [
      {
        // Its address carries a hash of the picture, so a browser may keep it. Version 15 of
        // Next.js said so by itself, version 16 makes the browser ask every time.
        source: '/icon.png',
        headers: [
          { key: 'Cache-Control', value: 'public, immutable, no-transform, max-age=31536000' },
        ],
      },
      {
        source: '/:path*',
        headers: [
          ...securityHeaders({
            supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL,
            production: process.env.NODE_ENV === 'production',
            allowGeolocation: true,
            googleMaps: Boolean(process.env.NEXT_PUBLIC_GOOGLE_MAPS_API_KEY),
            turnstile: Boolean(process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY),
          }),
          // Nothing in the signed-in app, Suskii Meet above all, is for search engines.
          { key: 'X-Robots-Tag', value: 'noindex, nofollow' },
        ],
      },
    ];
  },
};

export default nextConfig;
