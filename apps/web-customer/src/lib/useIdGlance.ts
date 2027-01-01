import { useQuery } from '@tanstack/react-query';
import type { CountryPack } from '@/mocks/types';
import { idState, type IdState } from './idState';
import { providerKycRepository } from './repositories';

/** How the person's ID stands, read once for a page that only says so. Undefined until it is known, and
 * where the country does not ask for both halves. */
export function useIdGlance(pack: CountryPack | undefined, enabled: boolean): IdState | undefined {
  const profile = useQuery({
    queryKey: ['provider', 'kyc'],
    queryFn: () => providerKycRepository.getKycProfile(),
    enabled,
  });
  return enabled && profile.data !== undefined ? idState(profile.data, pack) : undefined;
}
