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
  // `next dev` would write an AGENTS.md into this folder, and a build started by a coding agent
  // would stop to offer an upgrade. The repository has its own rules and its own scanners.
  agentRules: false,
  experimental: { agentUpgrade: false },
  // Nigerian Pidgin (/pcm) was retired on 2026-12-01: the platform is English
  // only. Old links and bookmarks keep working, permanently moved to /en with
  // the rest of the path and the query string carried over.
  async redirects() {
    return [
      { source: '/pcm', destination: '/en', permanent: true },
      { source: '/pcm/:path*', destination: '/en/:path*', permanent: true },
      // Where the payment gateway sends the customer back (the backend's default redirect,
      // PUBLIC_SITE_URL/pay/return). The gateway's query string is carried over.
      { source: '/pay/return', destination: '/en/pay/return', permanent: false },
    ];
  },
  async headers() {
    return [
      {
        source: '/:path*',
        // No Supabase origin: nothing on the public site talks to the backend, so its policy
        // does not name it.
        headers: securityHeaders({
          production: process.env.NODE_ENV === 'production',
          allowGeolocation: false,
        }),
      },
    ];
  },
};

export default nextConfig;
