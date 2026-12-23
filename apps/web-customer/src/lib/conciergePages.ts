import type { Dictionary } from './i18n/en';

/** One of this website's pages a card may open. */
export interface ConciergePage {
  /** What follows the locale: '' is the home page. */
  path: string;
  /** What the page calls itself. */
  title: (dict: Dictionary) => string;
}

/** A Meet page the website does not have: `/meet` says it is in the Android app and links there. */
const MEET: ConciergePage = { path: '/meet', title: (d) => d.meet.title };

/** Visibility, pause, read receipts, blocked people and deleting the profile. */
const MEET_ACCOUNT: ConciergePage = { path: '/meet/account', title: (d) => d.meetV5.accountTitle };

const MEET_UPS: ConciergePage = { path: '/meet/events', title: (d) => d.meetV5.eventsTitle };

const SETTINGS: ConciergePage = { path: '/settings', title: (d) => d.settings.title };

/**
 * The pages Ask Suskii may open (`open_page:<key>`, concierge v3), on this website: the concierge
 * function's `PAGES`, which tests/conciergePages.test.mjs holds this list to. A key not here shows
 * no card, whatever the server sent; every page still applies its own gate. The app's copy is
 * apps/mobile/lib/features/customer/concierge_pages.dart.
 */
const PAGES: ReadonlyMap<string, ConciergePage> = new Map<string, ConciergePage>([
  ['customer_home', { path: '', title: (d) => d.concierge.homePage }],
  ['my_requests', { path: '/requests', title: (d) => d.requests.listTitle }],
  ['messages', { path: '/messages', title: (d) => d.messages.title }],
  // The website keeps name, phone, address and theme on Settings, the app on Profile.
  ['customer_profile', SETTINGS],
  ['new_request', { path: '/requests/new', title: (d) => d.newRequest.title }],
  ['wallet', { path: '/wallet', title: (d) => d.wallet.title }],
  ['referrals', { path: '/referrals', title: (d) => d.referrals.title }],
  ['disputes', { path: '/disputes', title: (d) => d.disputes.title }],
  ['support', { path: '/support', title: (d) => d.support.title }],
  ['settings', SETTINGS],
  ['provider_onboarding', { path: '/provider/onboarding', title: (d) => d.provider.onboarding.title }],
  ['payout_accounts', { path: '/wallet/payout-accounts', title: (d) => d.payout.title }],
  ['provider_feed', { path: '/provider', title: (d) => d.provider.feed.title }],
  ['provider_jobs', { path: '/provider/jobs', title: (d) => d.provider.jobs.title }],
  ['provider_earnings', { path: '/provider/earnings', title: (d) => d.provider.earnings.title }],
  ['provider_offers', { path: '/provider/offers', title: (d) => d.provider.offers.title }],
  ['provider_tools', { path: '/provider/tools', title: (d) => d.provider.tools.title }],
  ['meet', MEET],
  ['meet_home', MEET],
  ['meet_chats', MEET],
  ['meet_explore', MEET],
  ['meet_activity', MEET],
  ['meet_account', MEET_ACCOUNT],
  ['meet_settings', MEET_ACCOUNT],
  ['meet_edit_profile', MEET],
  ['meet_photos', MEET],
  ['meet_privacy', MEET_ACCOUNT],
  ['meet_notifications', SETTINGS],
  ['meet_blocked', MEET_ACCOUNT],
  ['meet_verify', MEET],
  ['meet_vip', MEET],
  ['meet_basics', MEET],
  ['meet_membership_prefs', MEET],
  ['meet_filters', MEET],
  ['meet_safety', MEET],
  ['meet_requests', MEET],
  ['meet_status_new', MEET],
  ['meet_events', MEET_UPS],
  ['meet_events_map', MEET_UPS],
  // Not the form itself: "Host a meet-up" on the list asks for the date of birth before it.
  ['meet_event_new', MEET_UPS],
]);

export const CONCIERGE_PAGE_KEYS: readonly string[] = [...PAGES.keys()];

export function conciergePage(key: string | undefined): ConciergePage | undefined {
  return key === undefined ? undefined : PAGES.get(key);
}
