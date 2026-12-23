'use client';

import { skipToken, useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { jobsPlace } from '@/lib/jobsPlace';
import { bootstrapRepository, providerKycRepository } from '@/lib/repositories';
import { fill, mutedText } from './_shared';

/** Whether the browser gave no position when `ProviderHeartbeat` last asked for one. */
export const NO_POSITION = ['provider', 'no-position'] as const;

/**
 * Tells a provider without a position on the server how far their jobs reach. Somebody in another
 * town of their state read "You are online" and heard of nothing (V9, 2026-12-22). Going offline
 * deletes the position, as the privacy policy promises, so the same is said then.
 */
export function LocationNote({ online, dict }: { online: boolean; dict: Dictionary }) {
  const t = dict.provider.feed;
  const noPosition = useQuery<boolean>({ queryKey: NO_POSITION, queryFn: skipToken }).data === true;
  const shows = !online || noPosition;
  const profile = useQuery({
    queryKey: ['provider', 'kyc'],
    queryFn: () => providerKycRepository.getKycProfile(),
    enabled: shows,
  });
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  // The name of the area comes a moment later than the page: no other place is named meanwhile.
  if (!shows || profile.isPending || bootstrap.isPending) return null;
  const pack = bootstrap.data?.countryPack;
  const first = profile.data?.serviceAreaIds[0];
  const place = jobsPlace(
    dict,
    pack?.countryCode,
    pack?.serviceAreas?.find((area) => area.code === first),
  );
  return (
    <p data-testid="provider-location-note" className={mutedText}>
      {fill(online ? t.locationOff : t.offlineArea, { place })}
    </p>
  );
}
