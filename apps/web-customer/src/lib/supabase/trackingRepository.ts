// TrackingRepository over Supabase, as ADR-0009 designs it: the provider's app
// broadcasts its position on the job's private Realtime channel
// (`provider.location` on `job:{id}`, contracts v1.3.0 client-events.json),
// and the customer's map listens. It does not read `location_samples`: the RLS
// matrix gives participants the trail only after the job ends (audit
// 2026-09-27 Y.31). `job_live_position` gives them its newest point, which is
// what the map opens with and falls back on: a phone that stands still
// broadcasts nothing. Mirrors
// packages/suskii_data/lib/src/supabase/supabase_tracking_repository.dart.

import type { GeoPoint, LivePosition } from '@/mocks/types';
import type { Unsubscribe } from '@/mocks/repos/base';

import type { SupabaseGateway } from './gateway';

export const providerLocationEvent = 'provider.location';

/** How long the channel may be quiet before the last known position is asked for again. */
export const POSITION_REFRESH_MS = 20_000;

/** A payload's position, or undefined when it is not a valid one. */
export function pointFromLocationPayload(
  payload: Record<string, unknown>,
): GeoPoint | undefined {
  const { lat, lng } = payload;
  if (typeof lat !== 'number' || typeof lng !== 'number') return undefined;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return undefined;
  return { latitude: lat, longitude: lng };
}

export class SupabaseTrackingRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  /**
   * Where the provider of an active job is: the last place they were seen, at once, then each
   * position their phone sends. Nothing comes before they set off.
   */
  watchProviderLocation(
    jobId: string,
    onChange: (position: LivePosition) => void,
  ): Unsubscribe {
    let newest: number | undefined;
    let stopped = false;
    const add = (payload: Record<string, unknown>, at: number) => {
      const point = pointFromLocationPayload(payload);
      // The same sample asked for twice differs by the seconds it rounds to.
      if (stopped || point === undefined || (newest !== undefined && at - newest < 2000)) return;
      newest = at;
      onChange({ point, at: new Date(at) });
    };
    const ask = async () => {
      if (newest !== undefined && Date.now() - newest < POSITION_REFRESH_MS) return;
      try {
        const rows = await this.gateway.rpc('job_live_position', { p_request_id: jobId });
        const row = Array.isArray(rows) ? (rows[0] as Record<string, unknown> | undefined) : undefined;
        if (row) add(row, Date.now() - Number(row.seconds_ago) * 1000);
      } catch {
        // The next turn asks again, and the page says how old the last one is.
      }
    };
    const leave = this.gateway.watchBroadcast(`job:${jobId}`, providerLocationEvent, (payload) =>
      add(payload, Date.now()),
    );
    void ask();
    const timer = setInterval(() => void ask(), POSITION_REFRESH_MS);
    return () => {
      stopped = true;
      clearInterval(timer);
      leave();
    };
  }
}
