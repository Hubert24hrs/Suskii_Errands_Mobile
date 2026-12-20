import type { AppBootstrap } from '@/mocks/types';

/**
 * Switches the server turns on (`get_bootstrap`'s `feature_flags`), with no release:
 * - `promos`: the Promos page and the promo code box on the pay page.
 * - `referrals`: the Referrals page.
 */
export type FeatureSwitch = 'promos' | 'referrals';

/**
 * A switch the server does not send is off, and so is every switch until the bootstrap has
 * answered: a feature behind one stays hidden on a backend that has never heard of it.
 */
export function featureOn(bootstrap: AppBootstrap | undefined, feature: FeatureSwitch): boolean {
  return bootstrap?.featureFlags[feature] === true;
}
