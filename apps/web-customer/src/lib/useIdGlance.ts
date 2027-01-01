import { useQuery } from '@tanstack/react-query';
import type { CountryPack } from '@/mocks/types';
import { idState, type IdState } from './idState';
import { providerKycRepository } from './repositories';

/** How the person's ID stands, read once for a page that only says so. There is none where the country
 * does not ask for both halves, and none while `reading` or when it could not be read. */
export function useIdGlance(
  pack: CountryPack | undefined,
  enabled: boolean,
): { id: IdState | undefined; reading: boolean } {
  const profile = useQuery({
    queryKey: ['provider', 'kyc'],
    queryFn: () => providerKycRepository.getKycProfile(),
    enabled,
  });
  const known = enabled && profile.data !== undefined;
  return { id: known ? idState(profile.data, pack) : undefined, reading: enabled && profile.isPending };
}
