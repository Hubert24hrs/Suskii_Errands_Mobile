// Where jobs are looked for while the server has no position of a provider: around the centre of
// the first area they chose (`match_providers_all`, `provider_feed`). Nigeria's states are centred
// on their capitals; Lagos, the FCT and the areas of the other countries on their own middle.

import type { Dictionary } from '@/lib/i18n/en';
import type { ServiceArea } from '@/mocks/types';

const CENTRED_ON_ITSELF: ReadonlySet<string> = new Set(['lagos', 'abuja']);

export function jobsPlace(dict: Dictionary, countryCode: string | undefined, area: ServiceArea | undefined): string {
  const t = dict.provider.feed;
  if (!area) return t.areaCentreAny;
  const template = countryCode === 'NG' && !CENTRED_ON_ITSELF.has(area.code) ? t.areaCapital : t.areaCentre;
  return template.replace('{area}', area.name);
}
