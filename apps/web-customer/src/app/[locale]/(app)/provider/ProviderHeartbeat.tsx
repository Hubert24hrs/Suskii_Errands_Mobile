'use client';

import { useEffect } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { providerRepository } from '@/lib/repositories';
import { NO_POSITION } from './LocationNote';

/** Inside the two-minute matching window with room for one missed tick. */
const INTERVAL_MS = 45_000;

/**
 * While the provider is online, their position goes to the server: matching
 * only considers a position younger than two minutes, so without this an
 * online provider is never told about a request. Only while a provider page
 * is open — the browser gives no location in the background.
 */
export function ProviderHeartbeat() {
  const queryClient = useQueryClient();
  const home = useQuery({ queryKey: ['provider', 'home'], queryFn: () => providerRepository.getHomeSummary() });
  const online = home.data?.online ?? false;

  useEffect(() => {
    if (!online) return;
    const missing = (value: boolean) => queryClient.setQueryData<boolean>(NO_POSITION, value);
    if (typeof navigator === 'undefined' || !navigator.geolocation) {
      missing(true);
      return;
    }
    let had = false;
    const tick = () =>
      navigator.geolocation.getCurrentPosition(
        (p) => {
          had = true;
          missing(false);
          void providerRepository
            .reportPosition({ latitude: p.coords.latitude, longitude: p.coords.longitude }, p.coords.accuracy)
            .catch(() => undefined);
        },
        // Refused, or a device with its location switched off. A slow fix is neither, and the
        // server still has the position before it.
        (error) => {
          if (error.code === error.PERMISSION_DENIED || (error.code === error.POSITION_UNAVAILABLE && !had)) {
            missing(true);
          }
        },
        { enableHighAccuracy: false, timeout: 15_000, maximumAge: 30_000 },
      );
    tick();
    const timer = setInterval(tick, INTERVAL_MS);
    return () => clearInterval(timer);
  }, [online, queryClient]);

  return null;
}
