import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { NextConfig } from 'next';
import { securityHeaders } from '../../packages/web-config/securityHeaders';

const dirname = path.dirname(fileURLToPath(import.meta.url));

const nextConfig: NextConfig = {
  // Monorepo: trace output files from the repo root, not the user's home dir
  // (Next otherwise picks up a stray package-lock.json above the workspace).
  outputFileTracingRoot: path.join(dirname, '../..'),
  poweredByHeader: false,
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
