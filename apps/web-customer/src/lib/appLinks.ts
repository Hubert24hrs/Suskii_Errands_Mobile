import { PUBLIC_SITE_ORIGIN } from './referralLink';

/** The app's Play listing: web to app is allowed, never app to web (OD-39). */
export const PLAY_LISTING = 'https://play.google.com/store/apps/details?id=com.suskiierrands.app';

// The pages the app's TERMS_URL and PRIVACY_POLICY_URL name (apps/mobile/config/env/prod.json).
export const TERMS_URL = `${PUBLIC_SITE_ORIGIN}/en/legal/terms`;
export const PRIVACY_POLICY_URL = `${PUBLIC_SITE_ORIGIN}/en/legal/privacy`;
