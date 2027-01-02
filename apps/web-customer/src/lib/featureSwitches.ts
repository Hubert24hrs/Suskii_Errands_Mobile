import type { AppBootstrap } from '@/mocks/types';

/**
 * Switches the server turns on (`get_bootstrap`'s `feature_flags`), with no release:
 * - `promos`: the promo code box on the pay page. The Promos page and its home card need it
 *   too, but only the mock backend draws them: no real backend can list an account's promos or
 *   redeem a code outside a payment yet (`mockOnly` in components/FeatureSwitch.tsx).
 * - `referrals`: the Referrals page, and a friend's code beside the phone number at sign-up.
 * - `trip_share`: the Share live trip button on the tracking page. The server sends it off
 *   until `trip_share_base_url` names the page a link opens (`https://<this site>/en/trip#`,
 *   app/[locale]/trip): `create_trip_share` returns no link while that is unset (RB-08).
 * - `concierge.text`: Ask Suskii, its home card and its page. A new backend starts with it off, and
 *   staff turn it on in the console once the AI service answers.
 * - `kyc.id_details`: the ID form asks for the first name, the surname and the birth date as printed on
 *   the ID. Off until the privacy policy names them.
 */
export type FeatureSwitch = 'promos' | 'referrals' | 'trip_share' | 'concierge.text' | 'kyc.id_details';

/**
 * A switch the server does not send is off, and so is every switch until the bootstrap has
 * answered: a feature behind one stays hidden on a backend that has never heard of it.
 */
export function featureOn(bootstrap: AppBootstrap | undefined, feature: FeatureSwitch): boolean {
  return bootstrap?.featureFlags[feature] === true;
}
