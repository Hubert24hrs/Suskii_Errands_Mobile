'use client';
/// <reference types="google.maps" />

// Pick a point by moving the map under a fixed pin; blurred "providers near
// you" areas are drawn as circles, never providers (ADR-0022). Without a Maps
// key it shows a location card instead: "use my location" still sets the
// point, which is what matching needs. Mirrors apps/mobile/lib/app/maps.dart.

import { useEffect, useRef, useState } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { googleMapsApiKey, loadGoogleMaps } from '@/lib/maps';
import { lookUpMyAddress } from '@/lib/addressLookup';
import { placesRepository } from '@/lib/repositories';
import type { GeoPoint, NearbyArea } from '@/mocks/types';

/** Lagos Island: where the map opens when nothing better is known. */
const DEFAULT_CENTRE: GeoPoint = { latitude: 6.455, longitude: 3.3941 };

/** How long the map must rest before the pin's address is looked up. */
export const ADDRESS_DEBOUNCE_MS = 1200;
/** Smaller moves keep the address the pin already has. */
export const ADDRESS_MIN_MOVE_METRES = 25;

/** Metres between two points; equirectangular, exact enough for tens of metres. */
export function metresBetween(a: GeoPoint, b: GeoPoint): number {
  const rad = Math.PI / 180;
  const x = (b.longitude - a.longitude) * rad * Math.cos(((a.latitude + b.latitude) / 2) * rad);
  const y = (b.latitude - a.latitude) * rad;
  return 6_371_000 * Math.sqrt(x * x + y * y);
}

export function PickupMap({
  dict,
  point,
  areas,
  onChange,
  onAddress,
}: {
  dict: Dictionary;
  point?: GeoPoint;
  areas: NearbyArea[];
  onChange: (point: GeoPoint) => void;
  /**
   * When set, the pin's position is turned into an address: after "Use my
   * location", and when the map comes to rest somewhere new (debounced, one
   * lookup per move, each spending the hourly geocode allowance). The caller
   * decides whether to use it; a typed address is never overwritten.
   */
  onAddress?: (label: string) => void;
}) {
  const el = useRef<HTMLDivElement>(null);
  const map = useRef<google.maps.Map | null>(null);
  const circles = useRef<google.maps.Circle[]>([]);
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;
  const onAddressRef = useRef(onAddress);
  onAddressRef.current = onAddress;
  // Where the address shown was last looked up (or given from outside).
  const addressedAt = useRef<GeoPoint | undefined>(point);
  const addressTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const addressRequest = useRef(0);

  const lookUpAddress = async (p: GeoPoint) => {
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    const request = ++addressRequest.current;
    addressedAt.current = p;
    let label: string | null = null;
    try {
      label = await placesRepository.reverseGeocode(p, document.documentElement.lang || undefined);
    } catch {
      // No geocoder, the allowance spent or no network: the customer types.
    }
    if (request !== addressRequest.current) return;
    if (label) onAddressRef.current?.(label);
  };

  const pinSettled = (p: GeoPoint) => {
    onChangeRef.current(p);
    if (!onAddressRef.current) return;
    const last = addressedAt.current;
    if (last && metresBetween(last, p) < ADDRESS_MIN_MOVE_METRES) return;
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    addressTimer.current = setTimeout(() => void lookUpAddress(p), ADDRESS_DEBOUNCE_MS);
  };
  const pinSettledRef = useRef(pinSettled);
  pinSettledRef.current = pinSettled;

  useEffect(
    () => () => {
      if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
      addressRequest.current++;
    },
    [],
  );
  const [locating, setLocating] = useState(false);
  const [failed, setFailed] = useState<'denied' | 'off' | 'unavailable' | false>(false);
  const [mapError, setMapError] = useState(false);

  useEffect(() => {
    if (!googleMapsApiKey || !el.current) return;
    let cancelled = false;
    loadGoogleMaps()
      .then((maps) => {
        if (cancelled || !el.current) return;
        const start = point ?? DEFAULT_CENTRE;
        const m = new maps.Map(el.current, {
          center: { lat: start.latitude, lng: start.longitude },
          zoom: point ? 16 : 12,
          disableDefaultUI: true,
          zoomControl: true,
          gestureHandling: 'greedy',
          clickableIcons: false,
        });
        m.addListener('idle', () => {
          const c = m.getCenter();
          if (c) pinSettledRef.current({ latitude: c.lat(), longitude: c.lng() });
        });
        map.current = m;
      })
      .catch(() => setMapError(true));
    return () => {
      cancelled = true;
    };
    // The map is created once; the point moves it from here on.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    const m = map.current;
    if (!m || !window.google?.maps) return;
    for (const c of circles.current) c.setMap(null);
    circles.current = areas.map(
      (a) =>
        new window.google.maps.Circle({
          map: m,
          center: { lat: a.center.latitude, lng: a.center.longitude },
          // About a grid cell across: an area, never a spot.
          radius: 600,
          strokeWeight: 0,
          fillColor: '#FF6A2E',
          fillOpacity: 0.18,
          clickable: false,
        }),
    );
  }, [areas]);

  useEffect(() => {
    const m = map.current;
    if (!m || !point) return;
    const c = m.getCenter();
    if (c && Math.abs(c.lat() - point.latitude) < 1e-5 && Math.abs(c.lng() - point.longitude) < 1e-5) return;
    // A point given from outside comes with its own address.
    addressedAt.current = point;
    m.panTo({ lat: point.latitude, lng: point.longitude });
    m.setZoom(16);
  }, [point]);

  async function useMyLocation() {
    setLocating(true);
    setFailed(false);
    const lookup = await lookUpMyAddress(document.documentElement.lang || undefined);
    setLocating(false);
    const p = lookup.point;
    if (!p) {
      setFailed(lookup.denied ? 'denied' : lookup.off ? 'off' : 'unavailable');
      return;
    }
    addressedAt.current = p;
    addressRequest.current++;
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    onChange(p);
    if (lookup.label) onAddress?.(lookup.label);
    map.current?.panTo({ lat: p.latitude, lng: p.longitude });
    map.current?.setZoom(16);
  }

  const locate = (
    <button
      type="button"
      onClick={() => void useMyLocation()}
      disabled={locating}
      data-testid="map-use-my-location"
      className="w-fit rounded-md border border-outline px-md py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
    >
      {dict.map.useMyLocation}
    </button>
  );

  if (!googleMapsApiKey || mapError) {
    return (
      <div
        data-testid="map-fallback"
        className="flex flex-col gap-sm rounded-md border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised"
      >
        <p className="text-title-small text-ink-primary dark:text-ink-dark-primary">
          {point ? `📍 ${dict.map.pickupSet}` : dict.map.pickupNeeded}
        </p>
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{dict.map.unavailable}</p>
        {locate}
        {failed ? (
          <p role="alert" data-testid="map-location-error" className="text-body-small text-error dark:text-error-dark">
            {failed === 'denied'
            ? dict.address.denied
            : failed === 'off'
              ? dict.map.locationOff
              : dict.map.locationFailed}
          </p>
        ) : null}
      </div>
    );
  }

  return (
    <div className="flex flex-col gap-sm">
      <div className="relative h-64 overflow-hidden rounded-md border border-outline dark:border-outline-dark">
        <div ref={el} className="h-full w-full" data-testid="map-google" />
        {/* The pin stays in the middle; the map moves under it. */}
        <span
          aria-hidden
          className="pointer-events-none absolute left-1/2 top-1/2 -translate-x-1/2 -translate-y-full text-3xl"
        >
          📍
        </span>
      </div>
      <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{dict.map.pickupHint}</p>
      {locate}
      {failed ? (
        <p role="alert" data-testid="map-location-error" className="text-body-small text-error dark:text-error-dark">
          {failed === 'denied'
            ? dict.address.denied
            : failed === 'off'
              ? dict.map.locationOff
              : dict.map.locationFailed}
        </p>
      ) : null}
    </div>
  );
}
