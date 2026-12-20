import type { AppBootstrap } from '@/mocks/types';

/**
 * Switches the server turns on (`get_bootstrap`'s `feature_flags`), with no release:
 * - `promos`: the promo code box on the pay page. The Promos page and its home card need it
 *   too, but only the mock backend draws them: no real backend can list an account's promos or
 *   redeem a code outside a payment yet (`mockOnly` in components/FeatureSwitch.tsx).
 * - `referrals`: the Referrals page.
 * - `trip_share`: the Share live trip button on the tracking page. The server does not send it,
 *   so it is off: no `feature_flags` row names it. Turning it on takes that row with
 *   `client_visible` true, `trip_share_base_url` set (`create_trip_share` returns no link while
 *   it is unset), and a public page that shows a shared trip, which does not exist yet.
 */
export type FeatureSwitch = 'promos' | 'referrals' | 'trip_share';

/**
 * A switch the server does not send is off, and so is every switch until the bootstrap has
 * answered: a feature behind one stays hidden on a backend that has never heard of it.
 */
export function featureOn(bootstrap: AppBootstrap | undefined, feature: FeatureSwitch): boolean {
  return bootstrap?.featureFlags[feature] === true;
}
