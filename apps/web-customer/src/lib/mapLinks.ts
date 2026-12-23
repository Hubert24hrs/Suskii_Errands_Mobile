// Places on Google Maps by its documented links, which open the app on a phone that has it.

import type { GeoPoint } from '@/mocks/types';

// Fixed decimals: a number close to zero would print as 1e-7.
const coordinates = (at: GeoPoint) => `${at.latitude.toFixed(6)},${at.longitude.toFixed(6)}`;

/** The place itself. */
export function mapPlaceUrl(at: GeoPoint): string {
  return `https://www.google.com/maps/search/?api=1&query=${coordinates(at)}`;
}

/** The way there from wherever the reader is. */
export function mapDirectionsUrl(to: GeoPoint): string {
  return `https://www.google.com/maps/dir/?api=1&destination=${coordinates(to)}`;
}
