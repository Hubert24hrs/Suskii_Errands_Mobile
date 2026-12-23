// What a person sees who was sent a "Share live trip" link (get_shared_trip). They have no account
// and need none: the link is the permission, it ends with the errand, and it names nobody.

import type { GeoPoint, JobStatus } from '@/mocks/types';

/** When the server makes a link (`create_trip_share`): the errand is paid, and still running. */
export const TRIP_SHARE_STATUSES: ReadonlySet<JobStatus> = new Set([
  'paid_held',
  'assigned',
  'en_route',
  'arrived',
  'in_progress',
]);

/** How often the page asks again while there is something to follow, and while there is not. */
export const TRIP_REFRESH_MS = 15_000;
export const TRIP_IDLE_REFRESH_MS = 60_000;

/** After this long a position says why it may have stopped moving. */
export const TRIP_POSITION_OLD_MINUTES = 5;

/**
 * The link's token, `…/en/trip#<token>`. It sits after the `#` because a browser never sends that
 * part: whoever holds the token can follow the errand, so it must not end up in a server's log.
 */
export function tripTokenFromHash(hash: string): string | undefined {
  const token = hash.replace(/^#/, '').trim();
  return /^[A-Za-z0-9_-]{32,128}$/.test(token) ? token : undefined;
}

/** Whole minutes since the position was taken; never negative when this device's clock is slow. */
export function minutesSince(at: Date, now: Date): number {
  return Math.max(0, Math.floor((now.getTime() - at.getTime()) / 60_000));
}

/** A time of day, 14:05, on the reader's clock. */
export function timeText(date: Date): string {
  return new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit' }).format(date);
}

export function openInMapsUrl(point: GeoPoint): string {
  return `https://www.google.com/maps/search/?api=1&query=${point.latitude},${point.longitude}`;
}
