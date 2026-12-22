'use client';
/// <reference types="google.maps" />

// Pick a point by moving the map under a fixed pin; blurred "providers near
// you" areas are drawn as circles, never providers (ADR-0022). Without a Maps
// key it shows a location card instead: "use my location" still sets the
// point, which is what matching needs. With `showSearch` a box above it finds a
// typed address and puts the pin there, so a pin needs no location permission
// and no Maps key. Mirrors apps/mobile/lib/app/maps.dart.

import { useEffect, useId, useRef, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import { googleMapsApiKey, loadGoogleMaps } from '@/lib/maps';
import { browserPosition, lastKnownIfGranted } from '@/lib/addressLookup';
import { MAX_ADDRESS_SEARCH, MIN_ADDRESS_SEARCH, addressSearchText } from '@/lib/addressSearch';
import { FALLBACK_COUNTRY } from '@/lib/deviceCountry';
import { ErrorCodes, bootstrapRepository, isAppError, placesRepository } from '@/lib/repositories';
import type { FoundAddress, GeoPoint, NearbyArea } from '@/mocks/types';
import { useIsVisitor } from './Session';

/**
 * Where the map opens when nothing better is known (no point, no saved home,
 * no position): the middle of the country, zoomed out far enough to show it is
 * not a place anybody chose. It is never reported as the pin (see
 * pinCountsAsChosen); it used to be Lagos Island at street zoom, and a customer
 * in Anambra who did not move the map posted an errand in Lagos (B2).
 */
const MAP_STARTS: Record<string, { centre: GeoPoint; zoom: number }> = {
  RW: { centre: { latitude: -1.9403, longitude: 29.8739 }, zoom: 8 },
  // Wave 1 (ADR-0048): the one served city in each, Côte d'Ivoire's middle since it serves ten.
  GH: { centre: { latitude: 5.6037, longitude: -0.187 }, zoom: 10 },
  KE: { centre: { latitude: -1.2921, longitude: 36.8219 }, zoom: 10 },
  UG: { centre: { latitude: 0.3476, longitude: 32.5825 }, zoom: 10 },
  ZA: { centre: { latitude: -26.2041, longitude: 28.0473 }, zoom: 10 },
  CI: { centre: { latitude: 7.54, longitude: -5.5471 }, zoom: 6 },
};

export function defaultMapStart(countryCode?: string): { centre: GeoPoint; zoom: number } {
  const start = MAP_STARTS[countryCode?.toUpperCase() ?? ''];
  if (start) return start;
  return { centre: { latitude: 9.082, longitude: 8.6753 }, zoom: 6 };
}

/**
 * Whether the map coming to rest on `target` sets the pin. A map that opened
 * on the default centre and has not been touched is still there, which is
 * nobody's pickup; a real move (more than the tolerance) counts however it was
 * made. Mirrors pinCountsAsChosen in apps/mobile/lib/app/maps.dart.
 */
export function pinCountsAsChosen(chosen: boolean, startCentre: GeoPoint, target: GeoPoint, toleranceMetres = 50): boolean {
  return chosen || metresBetween(startCentre, target) > toleranceMetres;
}

/** How long the map must rest before the pin's address is looked up. */
export const ADDRESS_DEBOUNCE_MS = 1200;
/** Smaller moves keep the address the pin already has. */
export const ADDRESS_MIN_MOVE_METRES = 25;
/**
 * As near as this, the pin keeps an address that was searched for while it is moved to the right
 * door: looking that spot up would put a neighbour's number over the one the customer typed.
 */
const FOUND_ADDRESS_METRES = 150;

const NO_AREAS: NearbyArea[] = [];

/** Metres between two points; equirectangular, exact enough for tens of metres. */
export function metresBetween(a: GeoPoint, b: GeoPoint): number {
  const rad = Math.PI / 180;
  const x = (b.longitude - a.longitude) * rad * Math.cos(((a.latitude + b.latitude) / 2) * rad);
  const y = (b.latitude - a.latitude) * rad;
  return 6_371_000 * Math.sqrt(x * x + y * y);
}

export function PickupMap({
  dict,
  words = dict.map.pickup,
  point,
  areas = NO_AREAS,
  onChange,
  onAddress,
  onFound,
  onNoAddress,
  showSearch = false,
  offerMyLocation = true,
  startFromLastKnown = false,
}: {
  dict: Dictionary;
  /** What the pin stands for, when that is not the pickup. */
  words?: { set: string; needed: string; hint: string; notSet: string };
  point?: GeoPoint;
  areas?: NearbyArea[];
  onChange: (point: GeoPoint) => void;
  /**
   * Whether to show the address search. It asks only when the customer presses search: half an
   * address can match another place, and every ask spends their hourly allowance.
   */
  showSearch?: boolean;
  /** Whether "Use my location" is there. Not for a place everybody can see. */
  offerMyLocation?: boolean;
  /**
   * With no point, start from the browser's position when location is already
   * allowed (never prompts), and report it as the pin. Callers set it once they
   * know there is no saved home address, which comes first.
   */
  startFromLastKnown?: boolean;
  /**
   * When set, the pin's position is turned into an address: after "Use my
   * location", and when the map comes to rest somewhere new (debounced, one
   * lookup per move, each spending the hourly geocode allowance). The caller
   * decides whether to use it; a typed address is never overwritten.
   */
  onAddress?: (label: string) => void;
  /** The address a search found. Without it, the address goes to `onAddress` like any other. */
  onFound?: (label: string) => void;
  /** The pin is set and no address was found there. Only with `onAddress`. */
  onNoAddress?: () => void;
}) {
  const el = useRef<HTMLDivElement>(null);
  const map = useRef<google.maps.Map | null>(null);
  const circles = useRef<google.maps.Circle[]>([]);
  const pointRef = useRef(point);
  pointRef.current = point;
  const onChangeRef = useRef(onChange);
  onChangeRef.current = onChange;
  const onAddressRef = useRef(onAddress);
  onAddressRef.current = onAddress;
  // Where the address shown was last looked up (or given from outside), and how far the pin may
  // move and keep it.
  const addressedAt = useRef(point && { point, within: ADDRESS_MIN_MOVE_METRES });
  const addressTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const addressRequest = useRef(0);
  // Whether the pin is somewhere somebody chose: a point given from outside,
  // the browser's position, or the customer dragging the map. Until then the
  // map sits on the default centre and reports nothing.
  const chosen = useRef(point !== undefined);
  const startCentre = useRef<GeoPoint | undefined>(undefined);
  // Whether the map opened on a real pin, and whether the customer has
  // dragged it: only then does settling on the opening spot count, so a pin
  // set from the browser's position is never overwritten by the default centre.
  const startIsPin = useRef(false);
  const touched = useRef(false);
  const triedLastKnown = useRef(false);
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const isVisitor = useIsVisitor();
  const searchId = useId();
  const [searchText, setSearchText] = useState('');
  const [searching, setSearching] = useState(false);
  const [searchNote, setSearchNote] = useState<{ text: string; failed: boolean }>();
  // The search or location the pin is waiting for. An answer to any other comes too late: the
  // customer has placed the pin another way since.
  const placing = useRef(0);

  /** Each way of placing the pin takes over from the one before it. */
  const takeOver = () => {
    setSearching(false);
    setSearchNote(undefined);
    setLocating(false);
    setFailed(false);
    return ++placing.current;
  };

  /** Puts the pin where a search or the browser says. */
  const place = (p: GeoPoint, addressWithin = ADDRESS_MIN_MOVE_METRES) => {
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    addressRequest.current++;
    addressedAt.current = { point: p, within: addressWithin };
    chosen.current = true;
    onChangeRef.current(p);
    map.current?.panTo({ lat: p.latitude, lng: p.longitude });
    map.current?.setZoom(16);
  };

  const lookUpAddress = async (p: GeoPoint) => {
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    const request = ++addressRequest.current;
    addressedAt.current = { point: p, within: ADDRESS_MIN_MOVE_METRES };
    let label: string | null = null;
    try {
      label = await placesRepository.reverseGeocode(p, document.documentElement.lang || undefined);
    } catch {
      // No geocoder, the allowance spent or no network: the customer types.
    }
    if (request !== addressRequest.current) return;
    if (label) onAddressRef.current?.(label);
    else onNoAddress?.();
  };

  const pinSettled = (p: GeoPoint) => {
    const start = startCentre.current;
    if (start && !pinCountsAsChosen(touched.current || startIsPin.current, start, p)) return;
    chosen.current = true;
    onChangeRef.current(p);
    if (!onAddressRef.current) return;
    const last = addressedAt.current;
    if (last && metresBetween(last.point, p) < last.within) return;
    if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
    addressTimer.current = setTimeout(() => void lookUpAddress(p), ADDRESS_DEBOUNCE_MS);
  };
  const pinSettledRef = useRef(pinSettled);
  pinSettledRef.current = pinSettled;

  useEffect(
    () => () => {
      if (addressTimer.current !== undefined) clearTimeout(addressTimer.current);
      addressRequest.current++;
      placing.current++;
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
        const fallback = defaultMapStart(bootstrap.data?.countryPack.countryCode);
        // A point may have arrived while the script loaded.
        const given = pointRef.current;
        const start = given ?? fallback.centre;
        startCentre.current = start;
        startIsPin.current = given !== undefined;
        const m = new maps.Map(el.current, {
          center: { lat: start.latitude, lng: start.longitude },
          zoom: given ? 16 : fallback.zoom,
          disableDefaultUI: true,
          zoomControl: true,
          gestureHandling: 'greedy',
          clickableIcons: false,
        });
        // Any drag is the customer placing the pin.
        m.addListener('dragstart', () => {
          chosen.current = true;
          touched.current = true;
          takeOver();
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
    if (point) chosen.current = true;
    const m = map.current;
    if (!m || !point) return;
    const c = m.getCenter();
    if (c && Math.abs(c.lat() - point.latitude) < 1e-5 && Math.abs(c.lng() - point.longitude) < 1e-5) return;
    // A point given from outside comes with its own address; one the pin was just put on is marked.
    if (addressedAt.current?.point !== point) addressedAt.current = { point, within: ADDRESS_MIN_MOVE_METRES };
    m.panTo({ lat: point.latitude, lng: point.longitude });
    m.setZoom(16);
  }, [point]);

  // The browser's position, once, when nothing better is set and location is
  // already allowed. Never prompts.
  useEffect(() => {
    if (!startFromLastKnown || triedLastKnown.current || point !== undefined || chosen.current) return;
    triedLastKnown.current = true;
    let cancelled = false;
    void lastKnownIfGranted().then((p) => {
      if (cancelled || !p || pointRef.current !== undefined || chosen.current) return;
      chosen.current = true;
      onChangeRef.current(p);
      map.current?.panTo({ lat: p.latitude, lng: p.longitude });
      map.current?.setZoom(16);
      if (onAddressRef.current) void lookUpAddress(p);
    });
    return () => {
      cancelled = true;
      // Cut short before the answer: the next run may try again.
      triedLastKnown.current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [startFromLastKnown, point]);

  async function useMyLocation() {
    const run = takeOver();
    setLocating(true);
    const { point: p, denied, off } = await browserPosition();
    if (run !== placing.current) return;
    setLocating(false);
    if (!p) {
      setFailed(denied ? 'denied' : off ? 'off' : 'unavailable');
      return;
    }
    place(p);
    if (onAddressRef.current) await lookUpAddress(p);
  }

  /** Finds the typed address and puts the pin there. When it finds nothing, or cannot look, it says
   * so and the pin stays where it is. */
  async function search() {
    if (searching) return;
    const run = takeOver();
    const text = addressSearchText(searchText);
    if (text.length < MIN_ADDRESS_SEARCH || isVisitor) {
      setSearchNote({ text: isVisitor ? dict.map.searchSignIn : dict.map.searchTooShort, failed: true });
      return;
    }
    setSearching(true);
    let found: FoundAddress | null = null;
    let problem = dict.map.searchNothing;
    try {
      found = await placesRepository.searchAddress(text, {
        countryCode: bootstrap.data?.countryPack.countryCode ?? FALLBACK_COUNTRY,
        language: document.documentElement.lang || undefined,
      });
    } catch (error) {
      problem = isAppError(error, ErrorCodes.network)
        ? dict.errors.ERR_NETWORK
        : isAppError(error, ErrorCodes.rateLimited)
          ? dict.map.searchTooMany
          : dict.map.searchUnavailable;
    }
    if (run !== placing.current) return;
    setSearching(false);
    if (!found) {
      setSearchNote({ text: problem, failed: true });
      return;
    }
    const { label } = found;
    setSearchNote({ text: dict.map.searchFound.replace('{address}', () => label), failed: false });
    place(found.point, FOUND_ADDRESS_METRES);
    (onFound ?? onAddressRef.current)?.(label);
  }

  const searchBox = showSearch ? (
    <div className="flex flex-col gap-xs">
      <label htmlFor={searchId} className="text-label-large text-ink-primary dark:text-ink-dark-primary">
        {dict.map.searchLabel}
      </label>
      <div className="flex gap-sm">
        <input
          id={searchId}
          data-testid="map-search"
          type="search"
          enterKeyHint="search"
          maxLength={MAX_ADDRESS_SEARCH}
          placeholder={dict.map.searchHint}
          value={searchText}
          onChange={(e) => {
            setSearchText(e.target.value);
            setSearchNote(undefined);
          }}
          onKeyDown={(e) => {
            // The map can sit inside a form, which this must not send.
            if (e.key !== 'Enter' || e.nativeEvent.isComposing) return;
            e.preventDefault();
            void search();
          }}
          className="min-w-0 flex-1 rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
        />
        <button
          type="button"
          data-testid="map-search-go"
          disabled={searching}
          onClick={() => void search()}
          className="rounded-md border border-outline px-md py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
        >
          {searching ? dict.map.searching : dict.map.searchGo}
        </button>
      </div>
      {/* Read out as it changes: nothing else tells somebody who cannot see the map move. */}
      <p
        role="status"
        data-testid="map-search-note"
        className={`text-body-small ${
          searchNote?.failed ? 'text-error dark:text-error-dark' : 'text-ink-secondary dark:text-ink-dark-secondary'
        }`}
      >
        {searchNote?.text}
      </p>
    </div>
  ) : null;

  const locate = offerMyLocation ? (
    <button
      type="button"
      onClick={() => void useMyLocation()}
      disabled={locating}
      data-testid="map-use-my-location"
      className="w-fit rounded-md border border-outline px-md py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
    >
      {dict.map.useMyLocation}
    </button>
  ) : null;

  const locationProblem = failed ? (
    <p role="alert" data-testid="map-location-error" className="text-body-small text-error dark:text-error-dark">
      {failed === 'denied'
        ? dict.map.locationDenied
        : failed === 'off'
          ? dict.map.locationOff
          : dict.map.locationFailed}
    </p>
  ) : null;

  if (!googleMapsApiKey || mapError) {
    return (
      <div
        data-testid="map-fallback"
        className="flex flex-col gap-sm rounded-md border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised"
      >
        <p className="text-title-small text-ink-primary dark:text-ink-dark-primary">
          {point ? `📍 ${words.set}` : words.needed}
        </p>
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{dict.map.unavailable}</p>
        {searchBox}
        {locate}
        {locationProblem}
      </div>
    );
  }

  return (
    <div className="flex flex-col gap-sm">
      {searchBox}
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
      {point ? (
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{words.hint}</p>
      ) : (
        <p data-testid="map-pin-not-set" className="text-body-small text-brand-primary">
          {words.notSet}
        </p>
      )}
      {locate}
      {locationProblem}
    </div>
  );
}
