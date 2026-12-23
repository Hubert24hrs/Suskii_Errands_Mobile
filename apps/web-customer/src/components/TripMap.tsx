'use client';
/// <reference types="google.maps" />

import { useEffect, useRef, useState, type ReactNode } from 'react';
import type { Dictionary } from '@/lib/i18n/en';
import { googleMapsApiKey, loadGoogleMaps } from '@/lib/maps';
import type { GeoPoint } from '@/mocks/types';

export type TripPlaces = { pickup?: GeoPoint; destination?: GeoPoint; provider?: GeoPoint };
type Place = keyof TripPlaces;

const PLACES: readonly Place[] = ['pickup', 'destination', 'provider'];

// Google draws a light map in both of the site's themes, so each place has one colour in both,
// the same as in the app (apps/mobile/lib/app/trip_map.dart).
const COLOUR: Record<Place, string> = {
  pickup: '#127A48',
  destination: '#C41A0A',
  provider: '#1A73E8',
};

const latLng = (p: GeoPoint) => ({ lat: p.latitude, lng: p.longitude });

/**
 * An errand on a map: where it starts, where it goes and where the provider was last seen. Whoever
 * moves the map keeps their view until the provider leaves it. Without a map (no key, no network)
 * the page shows [fallback].
 */
export function TripMap({
  places,
  dict,
  fallback = null,
}: {
  places: TripPlaces;
  dict: Dictionary;
  fallback?: ReactNode;
}) {
  const t = dict.tripMap;
  const { pickup, destination, provider } = places;
  const el = useRef<HTMLDivElement>(null);
  const map = useRef<google.maps.Map | null>(null);
  const markers = useRef<Partial<Record<Place, google.maps.Marker>>>({});
  const latest = useRef(places);
  latest.current = places;
  const [state, setState] = useState<'loading' | 'ready' | 'none'>(googleMapsApiKey ? 'loading' : 'none');

  useEffect(() => {
    if (!googleMapsApiKey) return;
    let cancelled = false;
    loadGoogleMaps()
      .then((maps) => {
        const start = PLACES.map((p) => latest.current[p]).find((p) => p !== undefined);
        if (cancelled || !el.current || !start) return;
        map.current = new maps.Map(el.current, {
          center: latLng(start),
          zoom: 15,
          disableDefaultUI: true,
          zoomControl: true,
          gestureHandling: 'cooperative',
          clickableIcons: false,
        });
        setState('ready');
      })
      .catch(() => {
        if (!cancelled) setState('none');
      });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    const m = map.current;
    if (state !== 'ready' || !m) return;
    const { maps } = window.google;
    const isNew = provider !== undefined && markers.current.provider === undefined;
    for (const [place, point] of [
      ['pickup', pickup],
      ['destination', destination],
      ['provider', provider],
    ] as const) {
      const existing = markers.current[place];
      if (!point) {
        existing?.setMap(null);
        delete markers.current[place];
      } else if (existing) {
        existing.setPosition(latLng(point));
      } else {
        markers.current[place] = new maps.Marker({
          map: m,
          position: latLng(point),
          title: t[place],
          icon: {
            path: maps.SymbolPath.CIRCLE,
            scale: place === 'provider' ? 10 : 8,
            fillColor: COLOUR[place],
            fillOpacity: 1,
            strokeColor: '#FFFFFF',
            strokeWeight: 3,
          },
          zIndex: place === 'provider' ? 2 : 1,
        });
      }
    }
    const shown = [pickup, destination, provider].filter((p): p is GeoPoint => p !== undefined);
    if ((isNew || m.getBounds() === undefined) && shown.length > 1) {
      const bounds = new maps.LatLngBounds();
      for (const p of shown) bounds.extend(latLng(p));
      m.fitBounds(bounds, 48);
    } else if (provider && m.getBounds()?.contains(latLng(provider)) === false) {
      m.panTo(latLng(provider));
    }
  }, [state, pickup, destination, provider, t]);

  if (state === 'none') return <>{fallback}</>;
  return (
    <div>
      <div
        ref={el}
        role="region"
        aria-label={t.label}
        className="h-80 w-full overflow-hidden rounded-lg border border-outline bg-surface-muted dark:border-outline-dark dark:bg-surface-dark-muted"
      />
      <TripMapKey places={places} dict={dict} />
    </div>
  );
}

/** What the dots mean. */
export function TripMapKey({ places, dict }: { places: TripPlaces; dict: Dictionary }) {
  return (
    <ul className="mt-md flex flex-wrap gap-lg text-body-small text-ink-secondary dark:text-ink-dark-secondary">
      {PLACES.filter((place) => places[place] !== undefined).map((place) => (
        <li key={place} className="flex items-center gap-sm">
          <span aria-hidden="true" className="inline-block h-3 w-3 rounded-full" style={{ backgroundColor: COLOUR[place] }} />
          {dict.tripMap[place]}
        </li>
      ))}
    </ul>
  );
}

const PLOT_W = 640;
const PLOT_H = 320;
const PLOT_PAD = 40;
// About 200 metres: two places in one spot are not drawn at the two ends.
const PLOT_MIN_SPAN = 0.002;

/** The same places as dots on a plain field, for a site without a map. */
export function TripPlot({ places, dict }: { places: TripPlaces; dict: Dictionary }) {
  const points = PLACES.map((p) => places[p]).filter((p): p is GeoPoint => p !== undefined);
  if (points.length === 0) return null;
  const range = (values: number[]): [number, number] => {
    const min = Math.min(...values);
    const max = Math.max(...values);
    const spare = Math.max(0, PLOT_MIN_SPAN - (max - min)) / 2;
    return [min - spare, max + spare];
  };
  const [south, north] = range(points.map((p) => p.latitude));
  const [west, east] = range(points.map((p) => p.longitude));
  return (
    <div>
      <svg
        viewBox={`0 0 ${PLOT_W} ${PLOT_H}`}
        role="img"
        aria-label={dict.tripMap.label}
        className="w-full rounded-lg border border-outline bg-surface-muted dark:border-outline-dark dark:bg-surface-dark-muted"
      >
        {PLACES.map((place) => {
          const p = places[place];
          if (!p) return null;
          return (
            <circle
              key={place}
              cx={PLOT_PAD + ((p.longitude - west) / (east - west)) * (PLOT_W - 2 * PLOT_PAD)}
              cy={PLOT_H - PLOT_PAD - ((p.latitude - south) / (north - south)) * (PLOT_H - 2 * PLOT_PAD)}
              r={place === 'provider' ? 10 : 8}
              fill={COLOUR[place]}
              stroke="#FFFFFF"
              strokeWidth={3}
            />
          );
        })}
      </svg>
      <TripMapKey places={places} dict={dict} />
    </div>
  );
}
