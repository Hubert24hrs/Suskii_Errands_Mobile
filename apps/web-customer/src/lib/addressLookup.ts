// Where the browser is and, when Google knows one, the street address there.
// Never throws: a refused permission, no geolocation or a geocoder that is not
// set up all end in the customer typing. Mirrors apps/mobile/lib/app/
// address_lookup.dart.

import type { GeoPoint } from '@/mocks/types';
import { placesRepository } from './repositories';

export interface AddressLookup {
  point?: GeoPoint;
  label?: string;
  denied?: boolean;
  /** No position at all: on most devices, location is switched off. */
  off?: boolean;
}

export function browserPosition(): Promise<{ point?: GeoPoint; denied?: boolean; off?: boolean }> {
  return new Promise((resolve) => {
    if (typeof navigator === 'undefined' || !navigator.geolocation) return resolve({});
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ point: { latitude: p.coords.latitude, longitude: p.coords.longitude } }),
      (error) =>
        resolve({
          denied: error.code === error.PERMISSION_DENIED,
          off: error.code === error.POSITION_UNAVAILABLE,
        }),
      { enableHighAccuracy: true, timeout: 20_000, maximumAge: 120_000 },
    );
  });
}

/**
 * The browser's position, only when location is already allowed: never shows
 * the permission prompt. A cached fix (up to ten minutes old) is fine, since
 * it only says where a map starts and the person then checks the pin.
 */
export async function lastKnownIfGranted(): Promise<GeoPoint | undefined> {
  try {
    if (typeof navigator === 'undefined' || !navigator.geolocation || !navigator.permissions) return undefined;
    const status = await navigator.permissions.query({ name: 'geolocation' });
    if (status.state !== 'granted') return undefined;
    return await new Promise((resolve) => {
      navigator.geolocation.getCurrentPosition(
        (p) => resolve({ latitude: p.coords.latitude, longitude: p.coords.longitude }),
        () => resolve(undefined),
        { enableHighAccuracy: false, timeout: 10_000, maximumAge: 600_000 },
      );
    });
  } catch {
    return undefined;
  }
}

export async function lookUpMyAddress(language?: string): Promise<AddressLookup> {
  const { point, denied, off } = await browserPosition();
  if (!point) return { denied, off };
  try {
    const label = await placesRepository.reverseGeocode(point, language);
    return { point, label: label ?? undefined };
  } catch {
    return { point };
  }
}

/** The address step after sign in is asked once per browser. */
const PROMPT_KEY = 'suskii.addressPromptSeen';

export function addressPromptSeen(): boolean {
  try {
    return window.localStorage.getItem(PROMPT_KEY) === '1';
  } catch {
    return true;
  }
}

export function markAddressPromptSeen(): void {
  try {
    window.localStorage.setItem(PROMPT_KEY, '1');
  } catch {
    // Private mode: the step may be offered again, which is harmless.
  }
}
