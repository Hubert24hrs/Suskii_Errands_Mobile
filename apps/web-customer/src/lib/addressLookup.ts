// Where the browser is, for a map's pin. Never throws: a refused permission or no geolocation ends
// in the customer placing the pin another way.

import type { GeoPoint } from '@/mocks/types';

/** How long a browser is given to find where it is, once it may. */
export const POSITION_LIMIT_MS = 20_000;

/** `denied`: this site may not know. `off`: no position at all, which on most devices means
 * location is switched off. */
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
      { enableHighAccuracy: true, timeout: POSITION_LIMIT_MS, maximumAge: 120_000 },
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
